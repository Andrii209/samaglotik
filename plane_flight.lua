--@name Plane: Flight
--@author samaglotik
--@server

-------------------------------------------------------------------------------
-- Простой полёт пропа. Никакой физики самолёта — просто двигаем проп.
--
-- ПОДКЛЮЧЕНИЕ:
--   [Plane] -> проп (entity)        что двигать
--   [Seat]  -> кресло (entity)      опционально: в нём сидит пилот
--
-- УПРАВЛЕНИЕ (когда owner в кресле / рядом):
--   мышь        — куда смотрит, туда и летит
--   SHIFT       — быстрее
--   CTRL        — медленнее
-------------------------------------------------------------------------------

local MINSPD, MAXSPD = 400, 5000
local ACCEL = 2000        -- разгон/торможение, u/s^2
local TURN = 6            -- резкость поворота

local st = { pitch = 0, yaw = 0, bank = 0, speed = MINSPD }
local cfgPlaneIn, cfgSeatIn

local plane, phys, pilot
local nextFind = 0
local lastCrash = -10

local K_UP   = IN_KEY.SPEED or IN_KEY.JUMP
local K_DOWN = IN_KEY.WALK or IN_KEY.DUCK

-------------------------------------------------------------------------------
-- Wire
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Plane", "Seat" },
		{ "entity", "entity" },
		{ "Проп самолёта", "Кресло (опционально)" }
	)
	wire.adjustOutputs(
		{ "Plane", "Speed", "SpeedKmh", "Altitude", "Pitch", "Roll", "Yaw" },
		{ "entity", "number", "number", "number", "number", "number", "number" },
		{ "Проп", "Скорость u/s", "Скорость км/ч", "Высота u",
		  "Тангаж", "Крен", "Курс" }
	)
end

-------------------------------------------------------------------------------
-- Мелочи
-------------------------------------------------------------------------------
local clamp = math.clamp or function(v, a, b)
	if v < a then return a elseif v > b then return b end
	return v
end

local function valid(e)
	return e ~= nil and e.isValid ~= nil and e:isValid()
end

local function angDiff(a, b)
	return (a - b + 180) % 360 - 180
end

local function physOf(e)
	if not valid(e) then return nil end
	local ok, p = pcall(function() return e:getPhysicsObject() end)
	if not ok or p == nil or p.isValid == nil or not p:isValid() then return nil end
	return p
end

-------------------------------------------------------------------------------
-- Поиск
-------------------------------------------------------------------------------
local function findPlane()
	if physOf(cfgPlaneIn) then return cfgPlaneIn end

	local ok, near = pcall(function()
		return find.inSphere(chip():getPos(), 400, { chip() })
	end)
	if ok and near then
		local best, bestMass
		for _, e in ipairs(near) do
			if physOf(e) then
				local m = 0
				pcall(function() m = e:getMass() or 0 end)
				if best == nil or m > bestMass then best, bestMass = e, m end
			end
		end
		return best
	end
end

local function findPilot()
	if not valid(plane) then return nil end

	local ok, players = pcall(function() return find.allPlayers() end)
	if ok and players then
		for _, p in ipairs(players) do
			if valid(p) and p:isAlive() and p:inVehicle() then
				local ok2, v = pcall(function() return p:getVehicle() end)
				if ok2 and valid(v) and v == cfgSeatIn then return p end
			end
		end
	end

	local o = owner()
	if valid(o) and o:isAlive() then
		local ok3, d = pcall(function() return (o:getPos() - plane:getPos()):getLength() end)
		if ok3 and d < 700 then return o end
	end
	return nil
end

-------------------------------------------------------------------------------
-- Захват
-------------------------------------------------------------------------------
local function attach(ent)
	plane = ent
	phys = physOf(ent)
	local a = ent:getAngles()
	st.pitch, st.yaw, st.bank = a[1], a[2], 0
	st.speed = MINSPD

	pcall(function() phys:enableGravity(false) end)
	pcall(function() phys:setDamping(0, 0) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	-- урон при ударе (можно удалить эти 12 строк)
	pcall(function()
		ent:addCollisionListener(function(cd)
			local now = timer.curtime()
			if now - lastCrash < 0.8 then return end
			local imp = tonumber(cd and cd.Speed) or 0
			if imp < 700 then return end
			lastCrash = now
			local p = pilot
			if not valid(p) or not p:isAlive() then return end
			local hp = p:getHealth() - (imp - 700) * 0.08
			if hp <= 0 then p:kill() else p:setHealth(hp) end
		end)
	end)

	printConsole("Plane: готово. Мышь — куда лететь, SHIFT/CTRL — скорость.")
	return true
end

local function detach()
	if valid(plane) then
		pcall(function() plane:removeCollisionListener() end)
		local p = physOf(plane)
		if p then
			pcall(function() p:enableGravity(true) end)
			pcall(function() p:setDamping(0.005, 0.01) end)
			pcall(function() p:setAngleVelocity(Vector(0, 0, 0)) end)
		end
	end
	plane, phys, pilot = nil, nil, nil
end

-------------------------------------------------------------------------------
-- Входы
-------------------------------------------------------------------------------
-- (заполняются из Wire-входов)

if wire then
	hook.add("Input", "cfg", function(name, value)
		if name == "Plane" then
			cfgPlaneIn = value
			nextFind = 0
		elseif name == "Seat" then
			cfgSeatIn = value
			nextFind = 0
		end
	end)
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local telAcc = 0

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(plane) or not phys or not phys:isValid() then
			detach()
			local found = findPlane()
			if found then attach(found) end
		end
		pilot = findPilot()
	end

	if not valid(plane) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	pcall(function() phys:wake() end)

	-- ===== управление ======================================================
	local flying = valid(pilot) and pilot:isAlive()

	if flying then
		local okA, aim = pcall(function() return pilot:getAimVector() end)
		if okA and aim then
			local aimYaw = math.deg(math.atan2(aim[2], aim[1]))
			local aimPitch = -math.deg(math.asin(clamp(aim[3], -1, 1)))

			local dy = angDiff(aimYaw, st.yaw)
			st.yaw = (st.yaw + dy * math.min(1, TURN * dt)) % 360
			st.pitch = clamp(st.pitch + (aimPitch - st.pitch) * math.min(1, TURN * dt), -85, 85)
			st.bank = st.bank + (clamp(dy * 2, -70, 70) - st.bank) * math.min(1, 5 * dt)
		end

		if pilot:keyDown(K_UP) then st.speed = st.speed + ACCEL * dt end
		if pilot:keyDown(K_DOWN) then st.speed = st.speed - ACCEL * dt end
	else
		-- без пилота: выравниваемся и тормозим
		st.pitch = st.pitch * (1 - 1.5 * dt)
		st.bank = st.bank * (1 - 1.5 * dt)
		st.speed = math.max(0, st.speed - ACCEL * dt)
	end
	st.speed = clamp(st.speed, 0, MAXSPD)

	-- ===== двигаем проп ====================================================
	local ang = Angle(st.pitch, st.yaw, st.bank)
	pcall(function() phys:setAngles(ang) end)

	local vel = ang:getForward() * st.speed

	-- не втыкаемся в землю
	local okP, pos = pcall(function() return plane:getPos() end)
	if okP and pos and pos[3] < 80 and vel[3] < 0 then
		vel = Vector(vel[1], vel[2], 0)
	end

	pcall(function() phys:setVelocity(vel) end)

	-- ===== телеметрия 10 Гц ================================================
	telAcc = telAcc + dt
	if wire and telAcc >= 0.1 then
		telAcc = 0
		local a = plane:getAngles()
		local p = plane:getPos()
		local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
		push("Plane", plane)
		push("Speed", st.speed)
		push("SpeedKmh", st.speed / 39.37 * 3.6)
		push("Altitude", p[3])
		push("Pitch", a[1])
		push("Roll", st.bank)
		push("Yaw", a[2] % 360)
	end
end)

hook.add("PlayerSpawn", "rescan", function() nextFind = 0 end)
hook.add("deinitialize", "cleanup", function() detach() end)
