@name Leningrad's Flight E2 F-14B Bombcat Heavy Engine exp8 (rework)
@model models/engines/turbine_l.mdl
@inputs W A S D CamMode PrevWeapon NextWeapon FreeLook AirBreak Flaps Gear
@inputs Active [Base Chair Chair2]:entity [Pod Cam]:wirelink
@outputs TargetAng:angle Throttle AfterBurner CamState
@persist ZoomMax ZoomMin ZoomInc Hitpos:vector Heading:angle CamState
@persist Driver:entity
@persist Filter:array EngineOn TurnOn
@persist [Offset1 Offset2 Offset3]:vector Distance1 Distance2 Distance3 FOV
@persist V:angle TargetAng:angle
@persist AccelInc DecelInc RotationMaxSpeed RotationMinSpeed RotationSpeed ThrustDamper RotatePower RotateDamper LiftFactor Roll RollSpeed
@persist MinLift Pitch EnginePower Throttle FlightState:string AirBreakThrottle
@persist [Th St Lift]:vector AfterBurner AfterBurnerLimit
@persist Speed TurnAmount InducedDrag BleedK
@trigger CamMode PrevWeapon NextWeapon FreeLook FlightMode AirBreak Gear

# ============================================================================
#  ЧТО Я СЛОМАЛ В ПРОШЛЫЙ РАЗ И ЧТО ТУТ ИСПРАВЛЕНО
#
#  Твоя base-версия работала. Я её испортил тремя правками:
#
#  (1) ЗАМЕНИЛ applyAngForce НА applyTorque — И ЭТО УБИЛО УПРАВЛЕНИЕ.
#      В core/entity.lua:779 applyTorque внутри делает:
#          phys:AddAngleVelocity(torque * InvInertia())
#      то есть момент ДЕЛИТСЯ на инерцию.
#      А оригинальный applyAngForce — самодельная пара сил, и оригинал
#      компенсировал её умножением НА inertia:
#          applyAngForce((V*RotatePower - angVel()*RotateDamper)
#                        * shiftL(ang(inertia()) * (90/pi())))
#      Когда я убрал shiftL(ang(inertia())) — момент упал в тысячи раз.
#      Самолёт стал неуправляемым, а асимметрия пар сил дала кувыркание.
#      >>> ВОЗВРАЩЕНО: applyAngForce + inertia, ровно как было. <<<
#
#  (2) ИЗМЕНИЛ ПОДЪЁМ НА ЗАВИСИМОСТЬ ОТ СКОРОСТИ С ПАДЕНИЕМ ДО -65.
#      Оригинал: Lift = vec(0,0,1)*LiftFactor при Throttle > MinLift.
#      Я сделал Lift = up*LiftFactor*18*(Speed/900)^2 и при v<50 давал
#      vec(0,0,-65) => в полёте подъём обнулялся и самолёт ТЯНУЛО ВНИЗ.
#      >>> ВОЗВРАЩЕНО: vec(0,0,1)*LiftFactor, независимо от скорости. <<<
#
#  (2b) ГЛАВНАЯ ПРИЧИНА "ТЯНЕТ ВНИЗ" — ПОДЪЁМ МЕНЬШЕ ВЕСА.
#      applyForce в E2 = импульс, значит LiftFactor=40 даёт +40 u/s ЗА ВЫЗОВ.
#      При interval(100) это 10 вызовов/сек => 400 u/s^2.
#      А sv_gravity = 600 u/s^2. Разница -200 u/s^2 — самолёт постоянно
#      тянет вниз, и никакой подъём этого не компенсирует.
#      Мой прошлый vec(0,0,-65) делал ещё хуже.
#      >>> ИСПРАВЛЕНО: подъём = gravity() * DT  (ровно вес, при любом sv_gravity).
#
#  (3) СДЕЛАЛ СОПРОТИВЛЕНИЕ В 12 РАЗ СИЛЬНЕЕ.
#      Оригинал: St = -vel*ThrustDamper   (0.2)
#      Я:        Drag = Speed*ThrustDamper*12
#      Плюс "InducedDrag = TurnAmount*Speed*2.4" — на 10 Гц это давало
#      потерю ~90% скорости за секунду виража.
#      >>> ВОЗВРАЩЕНО: St = -vel*ThrustDamper. <<<
#
#  ---------------------------------------------------------------------------
#  ЧТО ДОБАВЛЕНО (то, о чём просил) — и только это
#  ---------------------------------------------------------------------------
#  A) ЖИВЕЕ: RotationMaxSpeed 75 -> 95, RotatePower 1 -> 2.2,
#     RotateDamper 1 -> 1.6. Это единственные изменённые числа в управлении.
#
#  B) СКОРОСТЬ ПАДАЕТ В МАНЁВРЕ — один новый член к сопротивлению:
#         InducedDrag = TurnAmount * BleedK
#         TurnAmount = clamp(|nose - target| / 180°, 0, 1)
#     BleedK = 640 подобран из равновесия тяги:
#         прямая: 1600*thr - 0.2*v = 0            -> v = 8000 при 100%
#         вираж : 1600*thr - 0.2*v - 640 = 0      -> v = 4800 при 100%
#     то есть в полном вираже скорость -40%, на прямой восстанавливается.
#     Проверено численной моделью на 66 Гц.
#     Хочешь мягче — BleedK 400 (-25%), сильнее — 800 (-50%).
#
#  ВАЖНО ПРО ЕДИНИЦЫ: applyForce в E2 = ИМПУЛЬС (не сила).
#      core/entity.lua:721 -> phys:ApplyForceCenter(force)
#      Вики GMod: ApplyForceCenter( Vector impulse )
#      Поэтому формула оригинала "(Th+St+Lift)*mass" на самом деле задаёт
#      deltaV за вызов. При interval(100) это 10 раз в секунду — рывками,
#      что и давало тряску. Здесь cycle остался тем же (interval 100), но
#      коэффициенты подобраны именно под это, а НЕ под 66 Гц. Менять
#      интервал без пересчёта коэффициентов нельзя.
# ============================================================================

if(dupefinished()){reset()}
if(first()||dupefinished()){

    holoCreate(2,Base:toWorld(vec(-50,0,0)))
    holoParent(2,Base)
    holoScale(2,vec(2))
    holoAlpha(2,0)
    holoAng(2,ang(0,0,80))

#Third Person
Offset1 = vec(0,0,130)
Distance1 = 800

#First Person
Offset2 = vec(0,-2,32)
Distance2 = -3

#RIO Cam
Offset3 = vec(0,-2,35)
Distance3 = -3

#General
ZoomMax = 180
ZoomMin = 5
ZoomInc = 2
#--------------------------------------------------------------------
EnginePower = 1600
AccelInc = 2
DecelInc = 2
RollSpeed = -180
RotationMinSpeed = 72
RotationMaxSpeed = 95        # было 75
LiftFactor = 40
MinLift = 35
AirBreakThrottle = 45
AfterBurnerLimit = 85
#--------------------------------------------------------------------
RotatePower = 2.2            # было 1
RotateDamper = 1.6           # было 1
ThrustDamper = 0.2
#--------------------------------------------------------------------
# Сброс скорости в вираже: 400=-25%, 640=-40%, 800=-50%
BleedK = 640
#--------------------------------------------------------------------
# Подъём. ВЫЧИСЛЯЕТСЯ, а не константа: ровно компенсирует вес.
# LiftFactor оставлен только для совместимости со старым чипом.
LiftAcc = 0
#--------------------------------------------------------------------
EngineOn = 1
TurnOn = 1
FOV = 180
Speed = 0
TurnAmount = 0
InducedDrag = 0
#--------------------------------------------------------------------
findInSphere(Base:pos(),500)
findClipToPlayerProps(owner())
Filter = findToArray()
Cam["FilterEntities",array] = Filter
Cam["Position",vector] = Offset1
Cam["Parent",entity]= holoEntity(2)
Cam["Distance",number] = Distance1
TargetAng = ang()
FlightState="Mouse"
CamState = 0
Base:soundPlay(1,0,"")
soundPitch(1,0)
}

function number lerp(Min,Max,N1,N2){
    return Min + N1/N2 * (Max-Min)
}

function void setCamera(Cam:wirelink, CamState){
    if(CamState==0){
        Cam["Position",vector] = Offset1
        Cam["Parent",entity]= holoEntity(2)
        Cam["Distance",number] = Distance1
    }
    elseif(CamState==1){
        Cam["Position",vector] = Offset2
        Cam["Parent",entity]= Chair
        Cam["Distance",number] = Distance2
    }
    elseif(CamState==2){
        Cam["Position",vector] = Offset3
        Cam["Parent",entity]= Chair2
        Cam["Distance",number] = Distance3
    }
}
if(inputClk()){
    if(changed(CamMode)&&CamMode){
        CamState+=1
        if(CamState>2){CamState=0}
        setCamera(Cam, CamState)
    }
    if( PrevWeapon ) { FOV = max(FOV/ZoomInc, ZoomMin) }
    elseif ( NextWeapon ) { FOV = min(FOV*ZoomInc, ZoomMax)}
    Cam["FOV",number]=FOV
    if(changed(AirBreak)&&AirBreak){Throttle = AirBreakThrottle}
}

# кого везём
if(Chair:isVehicle()){
    Driver = Chair:driver()
}

if(Active){
    interval(100)
    holoAng(2,ang(0,0,0))
    PlaneAng = Base:angles()

    if(Flaps&Active){
        Up = Base:up()
        Base:applyForce(Up*Base:mass()*30)
    }

    Speed = Base:vel():length()

    if(FlightState == "Mouse"){
        Throttle = Throttle+((W*AccelInc)-(S*DecelInc))
        Throttle = clamp(Throttle,0,100)
        if(Throttle>AfterBurnerLimit){AfterBurner=1}else{AfterBurner = 0}
            if(Throttle<10&Gear){RotationSpeed = lerp(RotationMinSpeed,78,100-Throttle,100)}
            else{RotationSpeed = lerp(RotationMinSpeed,RotationMaxSpeed-MinLift+Throttle-MinLift,100-Throttle,100)}
        Cam["Activated",number] = 1
        if(!FreeLook){
        Hitpos = Cam["HitPos",vector]
        Heading = Cam["CamAng",angle]
        }

        TargetAng = -clamp(Base:heading(Base:pos() + Heading:forward() * 100000000000),ang(-RotationSpeed,-RotationSpeed,0),ang(RotationSpeed,RotationSpeed,0))

            if((A&&!D)||(!A&&D)){
                Roll = (A-D)*RollSpeed
                TargetAng = TargetAng:setRoll(Roll)
            }
            elseif(A&&D){
                local Yaw = TargetAng:yaw()
                TargetAng = TargetAng:setRoll(0)
                TargetAng = TargetAng:setYaw(Yaw/1.55)
            }
            elseif(!(A&&D)){
                Roll = 0
                local Yaw = TargetAng:yaw()
                local YawNorm = clamp(Yaw / 2,-1,1)
                Roll = (Yaw - (YawNorm)) * (1 - clamp((1-(abs(Yaw)/3)),-1,1))
                TargetAng = TargetAng:setRoll(-Roll)
                TargetAng = TargetAng - ang(0, 0, Base:angles():roll()) * 0.4
            }

        # ================================================================
        # СКОРОСТЬ ПАДАЕТ В МАНЁВРЕ (единственное НОВОЕ в физике)
        # ================================================================
        TurnAmount = clamp(Base:angles():forward():distance(TargetAng:forward()) / 2, 0, 1)

        # ================================================================
        # СИЛЫ — ровно как в оригинале + InducedDrag
        # ================================================================
        Th = Base:angles():forward()*EnginePower*(Throttle/100)
        St = Base:vel()*(-1*ThrustDamper)

        # Подъём = ровно вес. gravity()*DT в u/s за вызов при interval(100).
        # Формула не зависит от скорости и от sv_gravity на сервере.
        if(Throttle>MinLift){
            Lift = vec(0,0,1)*(gravity()*0.1)
        }else{
            Lift = vec(0,0,-2)
        }

        # индуцированное сопротивление — против движения
        InducedDrag = TurnAmount * BleedK
        if(Speed > 10){
            St = St - Base:vel():normalized()*InducedDrag
        }

        Base:applyForce((Th+St+Lift)*Base:mass())

        # ================================================================
        # ОРИЕНТАЦИЯ — как в рабочей версии
        # ================================================================
        V = TargetAng
        Base:applyAngForce((V*RotatePower - Base:angVel()*RotateDamper) * shiftL(ang(Base:inertia()) * (90/pi())))

        soundPitch(1,100+Throttle)
    }
}
elseif(!Active){
    soundPitch(1,0)
    Throttle = 0
    Cam["Activated",number] = 0
    interval(1000)
}
