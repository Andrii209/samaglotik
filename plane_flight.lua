--@name Plane: Flight
--@author samaglotik
--@shared

-------------------------------------------------------------------------------
-- ПОЛЁТ ПРОПА — серверная половина.
--
-- Модель: цель — ТОЧКА, куда смотрит пилот (getEyeTrace), а не направление.
-- Самолёт доворачивает НОС к этой точке и подтягивается к ней, но:
--   * не может лететь без скорости  → на земле не взлетит вертикально;
--   * не может набирать высоту, если скорость меньше speedLift;
--   * не может висеть: гравитация тянет вниз, пока есть скорость.
-- Другими словами — это «самолёт», а не летающий куб.
--
-- ПОДКЛЮЧЕНИЕ (провода):
--   [Plane] -> проп самолёта
--   [Seat]  -> кресло (опционально; без него ищет рядом)
--
-- УПРАВЛЕНИЕ (когда владелец в кресле):
--   мышь    — куда поставить точку прицела
--   SHIFT   — газ больше, CTRL — меньше
--   A / D   — крен влево / вправо
--   W / S   — быстрый тангаж вверх / вниз
--
-- Пока владелец НЕ в кресле — самолёт стоит на месте.
-------------------------------------------------------------------------------

if SERVER then

-------------------------------------------------------------------------------
-- Настройки (правь тут, без проводов)
-------------------------------------------------------------------------------
local CFG = {
	-- скорость
	speedIdle   = 0,      -- без газа
	speedMin    = 900,    -- минимальная, чтобы держаться в воздухе
	speedMax    = 4200,
	speedAccel  = 450,    -- разгон/торможение, u/s^2
	speedLift   = 1100,   -- ниже этой скорости нельзя набирать высоту

	-- гравитация: тянет вниз, если скорость мала (не даёт висеть/взлетать с места)
	gravity     = 300,

	-- доворот носа
	pitchMax    = 60,
	pitchRate   = 50,     -- град/с
	bankMax     = 65,
	bankRate    = 80,
	turnRate    = 65,     -- рыскание, град/с

	-- подтягивание к точке прицела
	reachDist   = 3000,   -- ближе не подтягиваемся (иначе дёргает)
	reachPull   = 0.55,   -- доля скорости на подтягивание

	groundClear = 90,
}

-------------------------------------------------------------------------------
local st = {
	pitch = 0, yaw = 0, bank = 0,
	speed = CFG.speedIdle,
}

local plane, phys, seat, seatIn, planeIn, pilot
local nextFind = 0

-------------------------------------------------------------------------------
-- Wire
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Plane", "Seat" },
		{ "entity", "entity" },
		{ "Проп самолёта", "Кресло (иначе найдётся рядом)" }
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

-- плавное приближение к цели: не зависит от FPS, без рывков
local function approach(cur, target, rate, dt)
	local d = target - cur
	local maxStep = rate * dt
	if math.abs(d) <= maxStep then return target end
	return cur + (d > 0 and maxStep or -maxStep)
end

-------------------------------------------------------------------------------
-- Поиск пропа и кресла
-------------------------------------------------------------------------------
local function findPlane()
	if physOf(planeIn) then return planeIn end

	local ok, near = pcall(function()
		return find.inSphere(chip():getPos(), 500, { chip() })
	end)
	if not ok or not near then return nil end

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

-- кресло: подключённое проводом, иначе ближайший vehicle к пропу
local function findSeat()
	if valid(seatIn) then return seatIn end
	if not valid(plane) then return nil end

	local ok, near = pcall(function()
		return find.inSphere(plane:getPos(), 250, { chip(), plane })
	end)
	if not ok or not near then return nil end

	-- в первую очередь настоящее кресло (gmod_chair), иначе любой vehicle
	local fallback
	for _, e in ipairs(near) do
		if valid(e) then
			local okC, cls = pcall(function() return e:getClass() end)
			if okC and type(cls) == "string" then
				if string.find(cls, "chair", 1, true) then return e end
				if string.find(cls, "vehicle", 1, true) then fallback = fallback or e end
			end
		end
	end
	return fallback
end

-- пилот = владелец чипа, сидящий в кресле
local function findPilot()
	local o = owner()
	if not valid(o) then return nil end
	local okAlive, alive = pcall(function() return o:isAlive() end)
	if not okAlive or not alive then return nil end
	local ok, inVeh = pcall(function() return o:inVehicle() end)
	if not ok or not inVeh then return nil end

	local ok2, veh = pcall(function() return o:getVehicle() end)
	if not ok2 or not valid(veh) then return nil end

	-- кресло должно быть тем самым (или тем, что привязано к пропу)
	if valid(seat) and veh == seat then return o end

	if valid(plane) then
		local ok3, d = pcall(function() return (veh:getPos() - plane:getPos()):getLength() end)
		if ok3 and d and d < 400 then return o end
	end
	return nil
end

-------------------------------------------------------------------------------
-- attach / detach
-------------------------------------------------------------------------------
local function attach(ent)
	plane = ent
	phys = physOf(ent)
	local a = ent:getAngles()
	st.pitch, st.yaw, st.bank = a[1], a[2], 0
	st.speed = CFG.speedIdle

	pcall(function() phys:enableGravity(false) end)
	pcall(function() phys:setDamping(0.2, 0.3) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	printConsole("Plane: проп найден. Сядь в кресло — включается управление.")
	return true
end

local function detach()
	if valid(plane) then
		local p = physOf(plane)
		if p then
			pcall(function() p:enableGravity(true) end)
			pcall(function() p:setDamping(0.005, 0.01) end)
			pcall(function() p:setAngleVelocity(Vector(0, 0, 0)) end)
		end
	end
	plane, phys, pilot = nil, nil, nil
	st.speed = 0
end

-------------------------------------------------------------------------------
-- Входы
-------------------------------------------------------------------------------
if wire then
	hook.add("Input", "cfg", function(name, value)
		if name == "Plane" then
			planeIn = value
			nextFind = 0
		elseif name == "Seat" then
			seatIn = value
			nextFind = 0
		end
	end)
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local sendAcc = 0
local tellAcc = 0
local aimPoint = nil
local velZ = 0          -- вертикальная скорость (своя «гравитация»)

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(plane) or not phys or not phys:isValid() then
			detach()
			local found = findPlane()
			if found then attach(found) end
		end
		seat = findSeat()
		pilot = findPilot()
	end

	if not valid(plane) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	pcall(function() phys:wake() end)

	local flying = valid(pilot)

	-- ===== ввод ============================================================
	local inPitch, inBank, inSpeed = 0, 0, 0
	local aim = nil

	if flying then
		local function key(k)
			local ok, v = pcall(function() return pilot:keyDown(k) end)
			return (ok and v) and 1 or 0
		end

		inPitch = key(IN_KEY.BACK) - key(IN_KEY.FORWARD)
		inBank  = key(IN_KEY.MOVERIGHT) - key(IN_KEY.MOVELEFT)
		inSpeed = key(IN_KEY.SPEED or IN_KEY.JUMP) - key(IN_KEY.WALK or IN_KEY.DUCK)

		-- ТОЧКА прицела: куда игрок смотрит (trace в мир)
		local okT, tr = pcall(function() return pilot:getEyeTrace() end)
		if okT and tr then
			local okH, hit = pcall(function() return tr.Hit end)
			local okP, hp = pcall(function() return tr.HitPos end)
			if okH and hit and okP and hp then
				aim = Vector(hp[1], hp[2], hp[3])
			end
		end
		-- если не попали в мир (смотрим в небо) — берём точку далеко по взгляду
		if aim == nil then
			local okA, av = pcall(function() return pilot:getAimVector() end)
			if okA and av then
				aim = plane:getPos() + av * 6000
			end
		end
	end

	-- ===== скорость ========================================================
	local targetSpeed
	if flying then
		if inSpeed > 0 then
			targetSpeed = CFG.speedMax
		elseif inSpeed < 0 then
			targetSpeed = CFG.speedIdle
		else
			targetSpeed = math.max(st.speed, CFG.speedMin)
		end
	else
		targetSpeed = CFG.speedIdle
	end
	st.speed = approach(st.speed, targetSpeed, CFG.speedAccel, dt)

	-- ===== направление носа ===============================================
	local rollWanted = 0
	local wantYaw = st.yaw
	local wantPitch = st.pitch

	if flying and aim then
		local pos = plane:getPos()
		local toAim = aim - pos

		-- горизонтальный угол до точки
		local fwd = Angle(0, st.yaw, 0):getForward()
		local rightW = fwd:cross(Vector(0, 0, 1)):getNormalized()  -- в Source = вправо (-Y)

		local flat = Vector(toAim[1], toAim[2], 0)
		if flat:getLength() > 1 then
			flat = flat:getNormalized()
		else
			flat = fwd
		end

		local hErr = math.deg(math.atan2(flat:dot(rightW), flat:dot(fwd)))
		-- вертикаль: pitch>0 = нос вниз, а toAim[3] > 0 = цель выше носа
		local horizDist = math.sqrt(toAim[1] ^ 2 + toAim[2] ^ 2)
		local vErr = math.deg(math.atan2(toAim[3], math.max(horizDist, 1)))

		-- крен только A/D
		if inBank ~= 0 then
			rollWanted = inBank * CFG.bankMax
		end

		-- НОС К ТОЧКЕ: поворот вправо = yaw убывает
		wantYaw = (st.yaw - hErr) % 360
		wantPitch = clamp(-vErr, -CFG.pitchMax, CFG.pitchMax)

		-- W/S — быстрый тангаж поверх
		if inPitch ~= 0 then
			wantPitch = clamp(st.pitch - inPitch * 40, -CFG.pitchMax, CFG.pitchMax)
		end

		aimPoint = aim
	elseif not flying then
		wantPitch = 0
		wantYaw = st.yaw
		aimPoint = nil
	end

	st.yaw = (st.yaw + approach(0, angDiff(wantYaw, st.yaw), CFG.turnRate, dt)) % 360
	st.pitch = approach(st.pitch, clamp(wantPitch, -CFG.pitchMax, CFG.pitchMax),
		CFG.pitchRate, dt)
	st.bank = approach(st.bank, clamp(rollWanted, -CFG.bankMax, CFG.bankMax),
		CFG.bankRate, dt)

	-- ===== ГРАВИТАЦИЯ и подъёмная сила ====================================
	-- Набирать высоту можно, только если скорость выше speedLift.
	local canClimb = st.speed > CFG.speedLift

	if canClimb then
		-- скорость сама держит высоту: гасим просадку
		velZ = approach(velZ, 0, CFG.gravity * dt, dt)
	else
		-- медленно -> падаем
		velZ = approach(velZ, -CFG.gravity, CFG.gravity * 2, dt)
	end

	-- ===== применяем =======================================================
	local ang = Angle(st.pitch, st.yaw, st.bank)
	pcall(function() phys:setAngles(ang) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	local fwdV = ang:getForward()
	local vel = fwdV * st.speed

	-- ТОЧКА-ЦЕЛЬ: подтягиваемся к ней, но не «проскакиваем».
	-- Вектор на цель, ограниченный долей скорости — иначе бесконечный полёт.
	if aimPoint and flying then
		local toAim = aimPoint - plane:getPos()
		local d = toAim:getLength()
		if d > CFG.reachDist then
			local pull = toAim:getNormalized() * (st.speed * CFG.reachPull)
			vel = vel + pull
		end
	end

	vel[3] = vel[3] + velZ

	local okP, pos = pcall(function() return plane:getPos() end)
	if okP and pos and pos[3] < CFG.groundClear then
		if vel[3] < 0 then vel[3] = 0 end
		velZ = 0
		-- на земле разгон нужен, чтобы оторваться
		if st.speed < CFG.speedLift then vel[3] = 0 end
	end

	pcall(function() phys:setVelocity(vel) end)

	-- ===== телеметрия =====================================================
	sendAcc = sendAcc + dt
	if sendAcc >= 0.05 then
		sendAcc = 0
		local ply = owner()
		if valid(ply) then
			net.start("plane_cam")
			net.writeEntity(plane)
			net.writeFloat(st.speed)
			net.writeFloat((aimPoint and aimPoint[1]) or 0)
			net.writeFloat((aimPoint and aimPoint[2]) or 0)
			net.writeFloat((aimPoint and aimPoint[3]) or 0)
			net.send(ply)
		end
	end

	tellAcc = tellAcc + dt
	if tellAcc >= 0.2 then
		tellAcc = 0
		local ply = owner()
		if valid(ply) and flying then
			printConsole(string.format("spd=%d  climb=%s  aim=%s",
				math.round(st.speed), tostring(canClimb),
				aim and string.format("%.0f,%.0f,%.0f", aim[1], aim[2], aim[3]) or "nil"))
		end
	end
end)

hook.add("deinitialize", "cleanup", function() detach() end)

else -- ======================= CLIENT =====================================
-- Прицел на встроенном HUD + плавная камера.
-- Требует привязанного starfall_hud к процессору.

	local camPos, camAng, camFov
	local targetEnt
	local aimWX, aimWY, aimWZ = 0, 0, 0
	local speedNow = 0

	net.receive("plane_cam", function()
		targetEnt = net.readEntity()
		speedNow = net.readFloat()
		aimWX = net.readFloat()
		aimWY = net.readFloat()
		aimWZ = net.readFloat()
	end)

	local function smooth(cur, target, k, dt)
		return cur + (target - cur) * (1 - math.exp(-k * dt))
	end

	-- проекция 3D → экран
	local function toScreen(world)
		local resW, resH = render.getResolution()
		if not resW or resW <= 0 then return nil end

		local origin = render.getEyePos()
		local ang = render.getAngles()

		local d = (world - origin)
		local f = ang:getForward()
		local r = ang:getRight()
		local u = ang:getUp()

		local z = d:dot(f)
		if z <= 1 then return nil end     -- за камерой
		local x = d:dot(r)
		local y = d:dot(u)

		-- FOV берём из view setup (CalcView его меняет по скорости)
		local fov = 90
		local okV, vs = pcall(function() return render.getViewSetup(true) end)
		if okV and vs and vs.fov then fov = vs.fov end

		local fovScale = 1 / math.tan(math.rad(fov) * 0.5)
		local sx = resW * 0.5 + (x / z) * fovScale * resH * 0.5
		local sy = resH * 0.5 - (y / z) * fovScale * resH * 0.5
		return sx, sy, z
	end

	hook.add("CalcView", "cam", function(pos, ang, fov)
		if not targetEnt or not targetEnt:isValid() then return end

		local dt = timer.frametime()
		if not dt or dt <= 0 then dt = 0.015 end

		local desiredPos = targetEnt:localToWorld(Vector(-420, 0, 120))
		local desiredAng = targetEnt:getAngles()

		if camPos == nil then
			camPos, camAng, camFov = desiredPos, desiredAng, 90
		end

		camPos = Vector(
			smooth(camPos[1], desiredPos[1], 6, dt),
			smooth(camPos[2], desiredPos[2], 6, dt),
			smooth(camPos[3], desiredPos[3], 6, dt)
		)
		camAng = Angle(
			smooth(camAng[1], desiredAng[1], 14, dt),
			smooth(camAng[2], desiredAng[2], 14, dt),
			smooth(camAng[3], desiredAng[3], 8, dt)
		)
		camFov = smooth(camFov or 90, 90 + math.clamp(speedNow / 4000, 0, 1) * 15, 3, dt)

		return { origin = camPos, angles = camAng, fov = camFov }
	end)

	hook.add("drawhud", "reticle", function()
		if not render.isHUDActive() then return end
		if not targetEnt or not targetEnt:isValid() then return end

		local resW, resH = render.getResolution()
		if not resW or resW <= 0 then return end

		-- 1) кольцо перед самолётом (на линии его носа, далеко)
		local nose = targetEnt:getPos() + targetEnt:getAngles():getForward() * 2000
		local sx, sy, sz = toScreen(nose)
		if sx then
			render.setColor(Color(120, 220, 255, 230))
			render.drawCircle(sx, sy, 16)
			render.drawFilledCircle(sx, sy, 2)
		end

		-- 2) кружок туда, куда смотрит игрок
		local aim = Vector(aimWX, aimWY, aimWZ)
		local ax, ay, az = toScreen(aim)
		if ax then
			render.setColor(Color(255, 90, 70, 240))
			render.drawCircle(ax, ay, 10)
			render.drawLine(ax - 16, ay, ax + 16, ay)
			render.drawLine(ax, ay - 16, ax, ay + 16)
		end

		-- 3) линия между ними
		if sx and ax then
			render.setColor(Color(255, 255, 255, 70))
			render.drawLine(sx, sy, ax, ay)
		end
	end)
end
