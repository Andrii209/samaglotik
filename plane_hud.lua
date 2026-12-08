--@name Plane: HUD
--@author samaglotik
--@shared

-------------------------------------------------------------------------------
-- HUD (общий чип). Положи на второй процессор, включи Client.
--
-- Соедини проводом:  Plane: Flight  [Plane]  ->  Plane: HUD  [Plane]
-- (если провода нет — HUD поищет самолёт рядом с собой)
--
-- К процессору привяжи starfall_hud (Use по HUD'у) — иначе ничего не видно.
--
-- Показывает: скорость, высоту, вариометр, тангаж, крен, курс, STALL.
-------------------------------------------------------------------------------

local NET = "planehud"

-------------------------------------------------------------------------------
-- SERVER: получить самолёт и отправить своей же клиентской половине
-------------------------------------------------------------------------------
if SERVER then

	local planeIn
	local plane

	hook.add("Input", "planein", function(name, value)
		if name == "Plane" then planeIn = value end
	end)

	local function hasPhys(e)
		if e == nil or e.isValid == nil or not e:isValid() then return false end
		local ok, m = pcall(function() return e:getMass() end)
		return ok and m ~= nil
	end

	-- если провода нет — ищем самый здоровый физический рядом с чипом
	local function autoFind()
		local ok, near = pcall(function()
			return find.inSphere(chip():getPos(), 500, { chip() })
		end)
		if not ok or not near then return nil end
		local best, bestMass
		for _, e in ipairs(near) do
			if hasPhys(e) then
				local ok2, m = pcall(function() return e:getMass() end)
				m = (ok2 and tonumber(m)) or 0
				if best == nil or m > bestMass then best, bestMass = e, m end
			end
		end
		return best
	end

	local acc = 0
	hook.add("Tick", "hudsrv", function()
		local dt = game.getTickInterval()
		if not dt or dt <= 0 then dt = 1 / 66 end
		acc = acc + dt
		if acc < 0.1 then return end
		acc = 0

		if hasPhys(planeIn) then
			plane = planeIn
		elseif not hasPhys(plane) then
			plane = autoFind()
		end

		local ply = owner()
		if not ply or not hasPhys(plane) then return end

		net.start(NET)
		net.writeEntity(plane)
		net.send(ply)
	end)

	return
end

-------------------------------------------------------------------------------
-- CLIENT
-------------------------------------------------------------------------------
local C = {
	panel = Color(10, 14, 18, 170),
	edge  = Color(120, 200, 255, 110),
	text  = Color(215, 235, 255, 255),
	dim   = Color(150, 175, 195, 210),
	good  = Color(140, 240, 160, 255),
	warn  = Color(255, 190, 70, 255),
	bad   = Color(255, 80, 70, 255),
	amber = Color(255, 175, 45, 255),
	cyan  = Color(90, 220, 255, 220),
	empty = Color(40, 50, 60, 200),
	shadow= Color(0, 0, 0, 170),
}

local fBig   = render.createFont("Roboto", 40, 700, true)
local fSmall = render.createFont("Roboto", 16, 500, true)
local fTiny  = render.createFont("Roboto", 13, 500, true)

local plane

net.receive(NET, function()
	plane = net.readEntity()
end)

local function clamp(v, a, b)
	if v < a then return a elseif v > b then return b end
	return v
end

local function txt(s, x, y, align, font, col)
	render.setFont(font or fSmall)
	render.setColor(C.shadow)
	render.drawText(x + 1, y + 1, s, align)
	render.setColor(col or C.text)
	render.drawText(x, y, s, align)
end

local function box(x, y, w, h)
	render.setColor(C.panel)
	render.drawRoundedBox(4, x, y, w, h)
	render.setColor(C.edge)
	render.drawRoundedBox(4, x, y, w, 2)
end

hook.add("drawhud", "hud", function()
	if not render.isHUDActive() then return end
	if plane == nil or not plane:isValid() then return end

	local W, H = render.getResolution()
	if not W or W <= 0 then return end

	local vel = plane:getVelocity()
	local pos = plane:getPos()
	local ang = plane:getAngles()

	local spd    = vel:getLength()
	local alt    = pos[3]
	local vario  = vel[3]
	local pitch  = ang[1]
	local roll   = ang[3]
	local yaw    = ang[2] % 360

	local sc = clamp(W / 1920, 0.6, 1.4)
	local pw, ph = math.floor(640 * sc), math.floor(96 * sc)
	local px = math.floor(W * 0.5 - pw * 0.5)
	local py = math.floor(H - ph - 36 * sc)
	local mid = px + pw * 0.5

	box(px, py, pw, ph)

	-- скорость
	txt(tostring(math.round(spd / 39.37 * 3.6)), px + 24 * sc, py + 20 * sc,
		TEXT_ALIGN.LEFT, fBig)
	txt("км/ч", px + 26 * sc, py + 68 * sc, TEXT_ALIGN.LEFT, fTiny, C.dim)

	-- высота
	txt(tostring(math.round(alt / 39.37)), px + pw - 24 * sc, py + 20 * sc,
		TEXT_ALIGN.RIGHT, fBig)
	txt("м", px + pw - 26 * sc, py + 68 * sc, TEXT_ALIGN.RIGHT, fTiny, C.dim)

	-- вариометр
	local vH = 44 * sc
	local vTop = py + 24 * sc
	local vn = clamp(vario / 39.37 / 100, -1, 1)
	render.setColor(C.empty)
	render.drawRect(mid - 4 * sc, vTop, 8 * sc, vH)
	render.setColor(vn >= 0 and C.good or C.warn)
	local fh = math.abs(vn) * (vH / 2)
	if vn >= 0 then
		render.drawRect(mid - 4 * sc, vTop + vH / 2 - fh, 8 * sc, fh)
	else
		render.drawRect(mid - 4 * sc, vTop + vH / 2, 8 * sc, fh)
	end

	-- тангаж: полоса
	local tpW, tpH = 200 * sc, 10 * sc
	local tpX, tpY = mid - tpW / 2, py + 22 * sc
	render.setColor(C.empty)
	render.drawRect(tpX, tpY, tpW, tpH)
	render.setColor(C.dim)
	for i = -2, 2 do
		local tx = mid + (i / 2) * (tpW / 2)
		render.drawRect(tx - 1, tpY + tpH - 5 * sc, 2, 5 * sc)
	end
	render.setColor(C.cyan)
	render.drawRect(mid + clamp(pitch / 90, -1, 1) * (tpW / 2) - 1.5 * sc,
		tpY - 3 * sc, 3 * sc, tpH + 6 * sc)
	txt(math.round(pitch) .. "°", tpX + tpW + 8 * sc, tpY - 2 * sc,
		TEXT_ALIGN.LEFT, fTiny, C.dim)

	-- крен
	local rx, ry, rr = mid + 130 * sc, py + 56 * sc, 22 * sc
	render.setColor(C.empty)
	render.drawCircle(rx, ry, rr)
	render.setColor(C.dim)
	render.drawRect(rx - rr - 6 * sc, ry - 1, (rr * 2 + 12) * sc, 2)
	local br = math.rad(roll)
	render.setColor(C.amber)
	render.drawFilledCircle(rx + math.sin(br) * rr, ry - math.cos(br) * rr, 4 * sc)

	-- курс
	txt("HDG " .. math.round(yaw) .. "°", mid, py - 20 * sc,
		TEXT_ALIGN.CENTER, fSmall, C.dim)

	-- сваливание
	if spd > 1 and spd < 900 and math.floor(timer.curtime() * 3) % 2 == 0 then
		txt("STALL", mid, py - 46 * sc, TEXT_ALIGN.CENTER, fSmall, C.bad)
	end
end)
