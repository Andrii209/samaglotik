# Flight chips

Чипы для Garry's Mod: полёт пропа (самолёта) с управлением от мыши.

## `plane_e2.lua` — Expression 2 (основной)

Доработанный E2-чип `Leningrad's Flight F-14B Bombcat Heavy Engine exp8`.

Ставится на `gmod_wire_expression2` (E2), модель — `models/engines/turbine_l.mdl`.

### Что изменено относительно оригинала

**Живее в управлении**
- `RotationMaxSpeed` 75 → **95** — рули быстрее отклоняются
- `RotatePower` 1 → **2.2** — сильнее момент
- `RotateDamper` 1 → **1.6** — меньше раскачки

**Скорость падает в манёврах (главное)**
Добавлено индуцированное сопротивление. Считается `TurnAmount` — насколько
сильно самолёт отклонён от заданного направления (0..1), затем:

```
Drag        = Speed * ThrustDamper * 12
InducedDrag = TurnAmount * Speed * 2.4
```

На прямой скорость восстанавливается тягой, в вираже — теряется.

**Подъём зависит от скорости**
Оригинал давал `vec(0,0,1)*LiftFactor` независимо от скорости — самолёт мог
висеть на месте. Теперь:

```
Lift = up * LiftFactor * 18 * clamp(Speed/900, 0, 1.6)^2
```

На нуле скорости подъёма нет — падение.

**Устаревшее заменено (сверено с исходниками Wiremod)**

| Было | Почему плохо | Стало |
|---|---|---|
| `applyAngForce(ang)` | `core/entity.lua:742` — разбивает «момент» на пары `ApplyForceOffset`, физически это не момент | `applyTorque(vector)` — внутри `AddAngleVelocity(torque * InvInertia)` |
| `shiftL(ang(inertia()) * 90/pi())` | ручное жонглирование инерцией, чтобы скомпенсировать кривой `applyAngForce` | инерцию считает сам `applyTorque` |
| `Driver` всегда пустой | переменная объявлена, но не заполнялась | `Chair:driver()` с проверкой `isVehicle()` |

## `plane_flight.lua` — StarfallEx (альтернатива)

Порт той же логики на StarfallEx. Требует процессор Starfall, галочку `Client`
и привязанный `starfall_hud`. Подробности — в шапке файла.

## `backup/`

Архивные версии.
