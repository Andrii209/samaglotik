--@name Plane: HUD + Camera
--@author samaglotik
--@client

-------------------------------------------------------------------------------
-- КАМЕРА и ПРИЦЕЛ (клиент). Второй чип, вместе с Plane: Flight.
--
-- Как в War Thunder:
--   * камера сзади самолёта, но НЕ приклеена к носу —
--     мышью ты крутишь обзор вокруг самолёта;
--   * курсор на экране показывает, куда лететь;
--   * самолёт сам доворачивает туда (это делает серверный чип).
--
-- Требует starfall_hud, привязанный к процессору.
--
-- Входы (wire): [Plane] <- проп самолёта (от Plane: Flight [Plane])
-------------------------------------------------------------------------------

local NET = "planefly"

local plane
local camYaw, camPitch = 0, 0      -- свободный обзор вокруг самолёта
local smoothPos, smoothAng
local speed, throttle, stall, onGround = 0, 0, 0, 0
local alt, vario = 0, 0

-------------------------------------------------------------------------------
-- утилиты
-------------------------------------------------------------------------------
local function clamp(v, a, b)
	if v < a then return a elseif v > b then return b end
	return v
end

local function angInput(key)
	local ok, v = pcall(function() return input.isKeyDown(key) end)
	return (ok and v) and 1 or 0
end

-------------------------------------------------------------------------------
-- приём данных
-------------------------------------------------------------------------------
net.receive(NET, function()
	plane    = net.readEntity()
	speed    = net.readFloat()
	alt      = net.readFloat()
	vario    = net.readFloat()
	throttle = net.readFloat()
	stall    = net.readFloat()
	onGround = net.readFloat()
end)

-------------------------------------------------------------------------------
-- камера
-------------------------------------------------------------------------------
hook.add("CalcView", "planeCam", function()
	if not plane or not plane:isValid() then return end

	local dt = timer.frametime()
	if not dt or dt <= 0 then dt = 0.015 end

	-- свободный обзор мышью: вращаем камеру ВОКРУГ самолёта
	local mx, my = 0, 0
	pcall(function() mx, my = input.getCursorPos() end)
	local W, H = render.getResolution()
	if W and W > 0 then
		local dx = (mx - W * 0.5) / W       -- -0.5 .. 0.5
		local dy = (my - H * 0.5) / H
		camYaw = camYaw - dx * 90 * dt       -- обзор вокруг
		camPitch = clamp(camPitch - dy * 60 * dt, -35, 35)
		-- отпустил мышь в центр — камера плавно возвращается за хвост
		if math.abs(dx) < 0.02 and math.abs(dy) < 0.02 then
			camYaw = camYaw * (1 - math.min(1, 2.0 * dt))
			camPitch = camPitch * (1 - math.min(1, 2.0 * dt))
		end
	end

	local baseAng = plane:getAngles()
	local targetAng = Angle(-6 + camPitch, baseAng[2] + camYaw, 0)

	-- позиция: сзади по НАПРАВЛЕНИЮ КАМЕРЫ (а не по носу) + сглаживание
	local fwd = Angle(0, targetAng[2], 0):getForward()
	local wantPos = plane:getPos() - fwd * 520 + Vector(0, 0, 180)

	if not smoothPos then smoothPos = wantPos end
	if not smoothAng then smoothAng = targetAng end

	local k = 1 - math.exp(-8 * dt)
	smoothPos = Vector(
		smoothPos[1] + (wantPos[1] - smoothPos[1]) * k,
		smoothPos[2] + (wantPos[2] - smoothPos[2]) * k,
		smoothPos[3] + (wantPos[3] - smoothPos[3]) * k
	)

	local k2 = 1 - math.exp(-10 * dt)
	smoothAng = Angle(
		smoothAng[1] + (targetAng[1] - smoothAng[1]) * k2,
		smoothAng[2] + (((targetAng[2] - smoothAng[2] + 180) % 360) - 180) * k2,
		0
	)

	return { origin = smoothPos, angles = smoothAng, fov = 82 }
end)

-------------------------------------------------------------------------------
-- HUD
-------------------------------------------------------------------------------
local F_TINY = "DermaLarge"
local COL = {
	ok    = Color(150, 235, 255, 240),
	dim   = Color(160, 190, 210, 150),
	warn  = Color(255, 180, 60, 240),
	bad   = Color(255, 80, 70, 240),
	white = Color(240, 248, 255, 235),
	shadow= Color(0, 0, 0, 160),
}

local function txt(s, x, y, font, col, alignH)
	render.setFont(font or F_TINY)
	render.setColor(COL.shadow)
	render.drawText(x + 1, y + 1, s, alignH)
	render.setColor(col or COL.white)
	render.drawText(x, y, s, alignH)
end

hook.add("drawhud", "planeHud", function()
	if not render.isHUDActive() then return end

	local W, H = render.getResolution()
	if not W or W <= 0 then return end

	local cx, cy = W * 0.5, H * 0.5

	-- 1) ПРИЦЕЛ: круг в центре экрана (куда лететь)
	render.setColor(COL.ok)
	render.drawCircle(cx, cy, 34)
	render.drawCircle(cx, cy, 30)
	render.drawLine(cx - 46, cy, cx - 36, cy)
	render.drawLine(cx + 36, cy, cx + 46, cy)
	render.drawLine(cx, cy - 46, cx, cy - 36)
	render.drawLine(cx, cy + 36, cx, cy + 46)

	-- 2) точка прицела (маленький кружок)
	render.setColor(COL.white)
	render.drawFilledCircle(cx, cy, 2)

	-- 3) горизонт: линия тангажа
	if plane and plane:isValid() then
		local ang = plane:getAngles()
		local pitch = clamp(ang[1], -60, 60)

		render.setColor(Color(120, 220, 255, 110))
		local yOff = pitch * 2.2
		render.drawLine(cx - 160, cy + yOff, cx + 160, cy + yOff)

		-- крен: стрелка
		local bank = ang[3]
		local br = math.rad(bank)
		render.setColor(Color(255, 200, 90, 200))
		render.drawLine(cx, cy + 90, cx + math.sin(br) * 40, cy + 90 - math.cos(br) * 40)
	end

	-- 4) цифры: скорость и высота (как в WT — по бокам)
	local spd = math.round(speed / 39.37 * 3.6)
	local hgt = math.round(alt / 39.37)

	txt(tostring(spd), W * 0.5 - 220, H - 120, "DermaLarge", COL.white)
	txt("км/ч", W * 0.5 - 216, H - 84, F_TINY, COL.dim)

	txt(tostring(hgt), W * 0.5 + 220, H - 120, "DermaLarge", COL.white)
	txt("м", W * 0.5 + 224, H - 84, F_TINY, COL.dim)

	-- 5) вариометр: тонкая полоска справа
	if vario then
		local vn = clamp(vario / 600, -1, 1)
		local bx, by = W * 0.5 + 300, H - 130
		render.setColor(Color(40, 55, 65, 160))
		render.drawRect(bx, by, 8, 60)
		render.setColor(vn > 0 and COL.ok or COL.warn)
		if vn > 0 then
			render.drawRect(bx, by + 30 - math.abs(vn) * 30, 8, math.abs(vn) * 30)
		else
			render.drawRect(bx, by + 30, 8, math.abs(vn) * 30)
		end
	end

	-- 6) газ
	local gasW = 140
	local gx, gy = cx - gasW * 0.5, H - 60
	render.setColor(Color(35, 45, 55, 170))
	render.drawRect(gx, gy, gasW, 6)
	render.setColor(COL.ok)
	render.drawRect(gx, gy, gasW * clamp(throttle or 0, 0, 1), 6)
	txt("GAS " .. math.round((throttle or 0) * 100) .. "%", cx, H - 48,
		F_TINY, COL.dim, TEXT_ALIGN.CENTER)

	-- 7) сваливание
	if (stall or 0) > 0.45 and math.floor(timer.curtime() * 3) % 2 == 0 then
		txt("STALL", cx, cy + 120, "DermaLarge", COL.bad, TEXT_ALIGN.CENTER)
	end

	-- 8) нет данных
	if not plane or not plane:isValid() then
		if math.floor(timer.curtime() * 2) % 2 == 0 then
			txt("нет связи с Plane: Flight", cx, cy - 140, F_TINY, COL.warn,
				TEXT_ALIGN.CENTER)
		end
	end
end)
