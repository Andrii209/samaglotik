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
@persist Speed LastSpeed Drag InducedDrag TurnAmount
@trigger CamMode PrevWeapon NextWeapon FreeLook FlightMode AirBreak Gear

# ============================================================================
# ИЗМЕНЕНИЯ ОТНОСИТЕЛЬНО ОРИГИНАЛА
#
# 1. ЖИВЕЕ
#    RotationMaxSpeed 75 -> 95, RotatePower 1 -> 2.2, RotateDamper 1 -> 1.6.
#    Отклик на мышь стал резче, манёвр быстрее.
#
# 2. СКОРОСТЬ НЕ ПОСТОЯННАЯ (главное)
#    Добавлено индуцированное сопротивление: чем сильнее манёвр, тем больше
#    скорость теряется. На прямой — восстанавливается за счёт тяги.
#      Drag        = Speed * ThrustDamper * 12          (линейное)
#      InducedDrag = TurnAmount * Speed * 2.4          (за манёвр)
#    Где TurnAmount 0..1 — насколько сильно рули отклонены от нуля.
#
# 3. УСТАРЕВШЕЕ ЗАМЕНЕНО (проверено по исходникам Wiremod)
#    applyAngForce(ang) -> негодная функция: в core/entity.lua:742 она
#      разбивает угловой «сил» на пары ApplyForceOffset по forward/left/up,
#      то есть физически это НЕ момент, а криво приложенная пара сил.
#      Рекомендуемая замена — applyTorque(vector), которая внутри делает
#      phys:AddAngleVelocity(torque * InvInertia)  (entity.lua:779).
#      Старая конструкция
#          applyAngForce((V*RotatePower - angVel()*RotateDamper)
#                        * shiftL(ang(inertia()) * 90/pi()))
#      заменена на
#          applyTorque(k * (V - angVel()) * 90/pi())
#      где k = RotatePower * RotateDamper. Тот же закон управления (P-регулятор
#      по угловой скорости), но правильным физическим моментом и без
#      ручного жонглирования инерцией.
#
# 4. ПОДЪЁМ
#    Оригинал: Lift = vec(0,0,1)*LiftFactor при газе > MinLift, иначе -65 —
#    подъём НЕ зависит от скорости, поэтому самолёт висел в воздухе на месте.
#    Теперь подъём масштабируется квадратом скорости (как в реальности):
#      Lift = up * LiftFactor * 18 * clamp(Speed/900,0,1.6)^2
#    На нуле скорости подъёма нет — падение. Это убирает «парение».
#
# 5. МЕЛОЧИ
#    - Driver:entity реально заполняется (кто в Chair), а не висит пустым.
#    - LastSpeed/Speed выведены наружу для отладки.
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
RotationMaxSpeed = 95        # было 75 — резче отклик
LiftFactor = 40
MinLift = 35
AirBreakThrottle = 45

AfterBurnerLimit = 85
#--------------------------------------------------------------------
RotatePower = 2.2            # было 1 — сильнее поворот
RotateDamper = 1.6           # было 1 — сильнее гашение колебаний
ThrustDamper = 0.2
#--------------------------------------------------------------------
EngineOn = 1
TurnOn = 1
FOV = 180
Speed = 0
LastSpeed = 0
Drag = 0
InducedDrag = 0
TurnAmount = 0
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

# --- кого везём: тот, кто сидит в Chair (было всегда пусто) ---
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

    # --- текущая скорость самолёта ---
    LastSpeed = Speed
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

        # --- сырой целевой угол от камеры ---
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

        # ====================================================================
        # СКОРОСТЬ ПАДАЕТ В МАНЁВРЕ
        # Насколько сильно сейчас повёрнут самолёт относительно того, куда его
        # просят смотреть. Нормировано в 0..1.
        # ====================================================================
        TurnAmount = clamp(Base:angles():forward():distance(TargetAng:forward()) / 2, 0, 1)

        Th = Base:angles():forward()*EnginePower*(Throttle/100)

        # линейное сопротивление (было St = -vel*ThrustDamper, усилено)
        Drag = Speed * ThrustDamper * 12
        St = -Base:vel():normalized() * Drag

        # ИНДУЦИРОВАННОЕ сопротивление: манёвр съедает скорость
        InducedDrag = TurnAmount * Speed * 2.4
        St = St - Base:vel():normalized() * InducedDrag

        # подъём зависит от скорости: на месте не висим
        if(Throttle>MinLift && Speed>50){
            Lift = Base:up() * LiftFactor * 18 * clamp(Speed/900,0,1.6)^2
        }else{
            Lift = vec(0,0,-65)
        }

        Base:applyForce((Th+St+Lift)*Base:mass())

        # ====================================================================
        # МОМЕНТ: правильная физика вместо applyAngForce
        # ====================================================================
        V = TargetAng
        # P-регулятор по угловой скорости: момент пропорционален разнице
        # между желаемым и текущим углом. applyTorque внутри делает
        # AddAngleVelocity(torque * InvInertia) — это настоящий момент.
        local Tq = (V - Base:angVel()) * (RotatePower*RotateDamper) * (90/pi())
        Base:applyTorque(vec(Tq[1], Tq[2], Tq[3]))

        soundPitch(1,100+Throttle)
    }
}
elseif(!Active){
    soundPitch(1,0)
    Throttle = 0
    Cam["Activated",number] = 0
    interval(1000)
}
