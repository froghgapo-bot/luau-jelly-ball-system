--CREDITS: bogagh228 (Roblox) | bogaghps (Discord)
--!strict
--!native

--[[
	Signal block
	
	usage:
	
	local my_signal = Signal.new();
	
	local connection = my_signal:Connect(function(...) - creating the connection
		doing something;
	end);
	
	my_signal:Fire("Hello, world!"); - Fire method, calls all connected functions with given arguments
	
	connection:Disconnect(); - disconnecting connection
]]

type Connection = { -- what Connect hands back, also needed for the annotation on Signal

	IsConnected: boolean; -- Fire checks this before calling, Disconnect flips it to false

	Disconnect: (self: Connection) -> (); -- so Fire stops calling this connection, simple as that

	func: (...any) -> ();
};

type Signal = { -- signal instance shape, methods come from SignalClass via __index


	_callbacks: { Connection }; -- Fire walks this list and calls every Connection.func in it



	Connect: (self: Signal, func: (...any) -> ()) -> Connection; -- hook a function onto the signal, get a connection back

	Fire: (self: Signal, ...any) -> (); -- forwards every argument to each connected listener

	Destroy: (self: Signal) -> (); -- kills all callbacks and clears list, dead balls must not keep their closures alive

};

type SignalClass = { -- metatable side, __index points instances here for methods

	__index: SignalClass; -- lets instances fall back to the class methods

	new: () -> Signal; -- makes fresh signal, every ball needs own one

	Connect: (self: Signal, func: (...any) -> ()) -> Connection;

	Fire: (self: Signal, ...any) -> ();

	Destroy: (self: Signal) -> ();

};

--end of signal types

const Signal = {} :: SignalClass; -- the class itself, instances look up into it
Signal.__index = Signal; -- so instances find Connect/Fire here

function Signal.new(): Signal
	const self = setmetatable({ -- instance, methods come from the class via __index

		_callbacks = {} :: {Connection}; -- fresh list per instance, otherwise signals would share listeners

	}, Signal) :: Signal; -- typecasting for strict mode

	return self; -- setmetatable already wired __index, ready to use
end;

function Signal:Connect(func: (...any) -> ()): Connection -- returns handle so caller can detach later

	const callbacks = self._callbacks; -- captured so Disconnect below always edits this list

	const connection: Connection = {
		IsConnected = true; -- starts connected; Fire checks this flag before invoking func
		func = func; -- stored on connection so Fire does not have to close over the argument

		Disconnect = function(self: Connection): ()


			if not self.IsConnected then
				return; -- already disconnected, skip flag flip and table scan
			end;

			self.IsConnected = false; -- flag first, an in-flight Fire checks it before calling this callback

			const index = table.find(callbacks, self);
			if index then -- Destroy may have cleared callbacks already, table.remove(nil) would error
				table.remove(callbacks, index); -- drop exactly this one, its flag is already off for in-flight Fire
			end;
		end;
	};

	table.insert(self._callbacks, connection); -- signal owns connection until caller disconnects it

	return connection; -- caller needs it later to disconnect
end;

function Signal:Fire(...: any): ()

		--[[
			A copy of the array is necessary so that any Connect/Disconnect
			calls triggered during Fire do not modify the list being iterated over;
			otherwise, a subsequent listener might be skipped.
		]]
	for _, connection: Connection in table.clone(self._callbacks) do

		if connection.IsConnected then

			const callback: (...any) -> () = connection.func; -- snapshot func, listener may disconnect itself while running


			task.spawn(callback, ...); -- own thread, a yielding or failing listener cannot stop the rest

		end;

	end;
end;

function Signal:Destroy(): ()
	for _, connection: Connection in table.clone(self._callbacks) do
		connection:Disconnect(); -- drop every listener so ball closures can be collected
	end;

	table.clear(self._callbacks); -- destroyed signal must stay empty even if someone still holds a reference to it
end;

-- end of signal block

--[[
	the ball block
	
	usage:
	
	local ball = spawnBall(origin, direction, { Speed = 120 });
	
	ball.Signal:Connect(function(event: string, ...: any)
		-- "Bounced" carries normal and impactSpeed, "Destroyed" carries reason
	end);
	
	per frame flow: input -> spawnBall -> update -> moveBall -> springStep -> renderBall
	balls are client side only, fine for visual demo and server doesnt need to know about them
]]

type JellyState = {
	Compression: number; -- 0 is rest sphere, positive squashes along Axis, negative stretches it

	Velocity: number; -- spring speed, separate so compression overshoots zero and wobbles instead of snapping back

	Axis: Vector3; -- local Y axis, follows hit normal so squash always points into the wall
};

type Ball = { -- the ball type, not oop

	Part: BasePart; -- ball instance itself

	Mesh: SpecialMesh; -- sphere mesh that gets squashed, Part.Size stays uniform for collision

	Signal: Signal; -- own signal per ball, Bounced drives jelly spring and Destroyed is for outside listeners

	Position: Vector3; -- simulation position, copied into part CFrame by renderBall

	Velocity: Vector3; -- changed by gravity and wall reflections each frame

	Radius: number; -- just a size / 2 of ball, also spherecast radius so collision matches visible ball

	Gravity: number; -- pull strength, positive value pulls down

	Restitution: number; -- 0..1, how much normal speed survives after bounce

	Lifetime: number; -- seconds before forced removal, stops leftovers piling up

	Age: number; -- time alive, compared against Lifetime every frame

	Bounces: number; -- bounces done so far, checked before next reflection

	MaxBounces: number; -- hard cap, corners can trap slow ball in endless micro bounces

	Alive: boolean; -- guards double destroy from bounce loop and lifetime check

	Jelly: JellyState; -- visual spring only, physics never reads it back

};

type BallOptions = {
	Speed: number?; -- overrides BallConfig.Speed for one shot

	Radius: number?; -- collision radius too, so spherecast matches visible ball

	Gravity: number?; -- zero gives straight billiard line, positive pulls down

	Restitution: number?; -- clamped to 0..1, otherwise ball could gain energy

	Lifetime: number?; -- seconds before removal, keeps abandoned balls from piling up

	MaxBounces: number?; -- stops corner micro bounces from keeping ball alive forever

	Color: Color3?; -- omitted means random pick from BallColors
};

const BallConfig = table.freeze({ -- frozen, bad tuning write fails loudly instead of silently changing physics
	Speed = 90; -- studs per second, snappy enough while spherecast stays cheap

	Radius = 1.5; -- big enough to see squash from across the arena

	Gravity = 196.2 / 3; -- full gravity feels like stone, third gives lazy gummy arc

	Restitution = 0.84; -- ball usually runs out of bounces before it settles naturally

	Lifetime = 45; -- seconds, safety net for a ball stuck out of reach; bounces usually remove it sooner

	MaxBounces = 14; -- corners are energy traps, cap guarantees removal

	MaxBalls = 64; -- spam clicking should not flood workspace and tank framerate

	MaxStep = 0.06; -- caps lag spike dt, extra time is dropped on purpose so spring stays stable

	MaxBouncesPerFrame = 4; -- corner can hit two walls in one frame, cap keeps loop finite

	Skin = 0.02; -- push ball off surface, next spherecast would start inside wall otherwise

	AimDistance = 500; -- finite, so a miss still gives us target distance

	SpawnOffset = 3; -- spawn ahead of camera, otherwise ball covers the screen at first frame

	JellyStiffness = 40; -- low stiffness, slow visible wobble instead of quick snap

	JellyDamping = 3; -- light damping, keeps a few oscillations after every hit

	JellyKick = 0.08; -- converts impact speed into spring speed, picked by eye

	JellyMaxSquash = 0.58; -- near half thickness, more would look broken

	JellyMaxStretch = -0.42; -- negative compression, stretches along Axis

	SpawnStretch = 0.32; -- fresh ball starts stretched along flight direction and wobbles into sphere
});

const BallColors: { Color3 } = { -- saturated gummy flavors, enough punch after transparency
	Color3.fromRGB(255, 28, 70);
	Color3.fromRGB(39, 255, 24);
	Color3.fromRGB(255, 188, 162);
	Color3.fromRGB(50, 224, 212);
	Color3.fromRGB(0, 13, 255);
	Color3.fromRGB(215, 121, 255);
	Color3.fromRGB(255, 255, 255);
};

const RunService = game:GetService("RunService");
const UserInputService = game:GetService("UserInputService");
const Players = game:GetService("Players");

const Rng = Random.new(); -- private generator, math.random is global state shared with other scripts

const BallsFolder = Instance.new("Folder");
BallsFolder.Name = "JellyBalls";
BallsFolder.Parent = workspace; -- single folder lets spherecasts exclude every ball at once

const BallRayParams = RaycastParams.new();
BallRayParams.FilterType = Enum.RaycastFilterType.Exclude;
BallRayParams.FilterDescendantsInstances = { BallsFolder }; -- balls never collide with each other, only world
BallRayParams.RespectCanCollide = true; -- non colliding decorations are not walls
BallRayParams.IgnoreWater = true; -- water is visual here, letting balls pass through is fine

const AimRayParams = RaycastParams.new(); -- separate because aim ray also ignores local character
AimRayParams.FilterType = Enum.RaycastFilterType.Exclude;
AimRayParams.RespectCanCollide = true;
AimRayParams.IgnoreWater = true;

const Balls: { Ball } = {}; -- list of balls, spawn order so first one is oldest

const function renderBall(ball: Ball): ()
	const jelly = ball.Jelly;
	const squash = 1 - jelly.Compression; -- 0 gives 1, positive squeezes along Axis, negative stretches
	const bulge = 1 / math.sqrt(squash); -- volume stays the same, squeezed axis pushes material sideways

	const axis = jelly.Axis; -- local Y, follows hit normal or flight direction
	const reference = if math.abs(axis.Y) > 0.99 then Vector3.zAxis else Vector3.yAxis; -- vertical axis needs fallback
	const right = axis:Cross(reference).Unit; -- any perpendicular vector works for other axes
	const back = right:Cross(axis); -- right and axis are unit already so back is unit too

	ball.Mesh.Scale = Vector3.new(bulge, squash, bulge); -- squeeze local Y, X and Z bulge, Part.Size stays round
	ball.Part.CFrame = CFrame.fromMatrix(ball.Position, right, axis, back); -- matrix keeps local Y on the squash axis
end;

const function springStep(ball: Ball, dt: number): ()
	const jelly = ball.Jelly;

	--[[
		hooke spring with damping
		without damping the squash would never fade and ball would look like its vibrating forever
	]]
	const force = -BallConfig.JellyStiffness * jelly.Compression - BallConfig.JellyDamping * jelly.Velocity;

	jelly.Velocity += force * dt; -- speed first, semi implicit euler stays stable on low framerate
	jelly.Compression += jelly.Velocity * dt;
	const stretch = BallConfig.JellyMaxStretch; -- local aliases keep clamp line under 120 chars
	const squashLimit = BallConfig.JellyMaxSquash;
	jelly.Compression = math.clamp(jelly.Compression, stretch, squashLimit); -- lag spike must not flip shape inside out
end;

const function removeBall(ball: Ball, reason: string): ()
	if not ball.Alive then -- bounce loop and lifetime check can both try to kill same ball
		return;
	end;

	ball.Alive = false; -- flip first so listeners already see it dead

	ball.Signal:Fire("Destroyed", reason); -- before Destroy obviously, otherwise listeners get muted
	ball.Signal:Destroy(); -- drop listeners so ball closure can be collected
	ball.Part:Destroy(); -- part is local only, nothing to clean on server
end;

const function moveBall(ball: Ball, dt: number): ()
	ball.Velocity += Vector3.new(0, -ball.Gravity * dt, 0); -- speed first, arc stays consistent every frame

	local remaining = dt; -- after bounce ball keeps moving with leftover time in this frame

	for _ = 1, BallConfig.MaxBouncesPerFrame do -- corner can eat few hits in one frame, cap keeps loop finite
		const velocity = ball.Velocity;
		const speed = velocity.Magnitude;

		if speed < 1e-4 or remaining <= 0 then -- tiny speed breaks normalization, no time left means done
			break;
		end;

		--[[
			spherecast instead of raycast, a ray has no radius and would let ball corners
			clip into walls before center even touches them
		]]
		const hit = workspace:Spherecast(ball.Position, ball.Radius, velocity * remaining, BallRayParams);

		if not hit then -- free flight, whole remaining step fits without touching anything
			ball.Position += velocity * remaining;
			break;
		end;

		const normal = hit.Normal;
		if normal.Magnitude < 1e-4 then -- already overlapping geometry gives zero normal, nothing to reflect off
			removeBall(ball, "stuck");
			return;
		end;

		const incoming = velocity:Dot(normal); -- negative when flying into surface, positive when moving away

		ball.Position += velocity / speed * hit.Distance + normal * BallConfig.Skin; -- center travel + tiny skin gap
		remaining -= hit.Distance / speed; -- spherecast gives studs, convert back to time

		if incoming >= 0 then -- skin push moves away already, reflecting would add free energy
			continue;
		end;

		if ball.Bounces >= ball.MaxBounces then -- cap reached, kill ball before it bounces forever
			removeBall(ball, "bounces");
			return;
		end;

		ball.Velocity = velocity - normal * ((1 + ball.Restitution) * incoming); -- reflect, keep restitution of normal speed
		ball.Bounces += 1;

		ball.Signal:Fire("Bounced", normal, -incoming); -- jelly listener squashes ball, outside listeners get same event
	end;
end;

const function update(dt: number): ()
	for index = #Balls, 1, -1 do -- reverse loop, removal does not shift unchecked balls
		const ball = Balls[index];

		ball.Age += dt; -- lifetime counts simulated time, even while ball is stuck

		if ball.Age >= ball.Lifetime then
			removeBall(ball, "lifetime"); -- old balls removed so world does not fill with leftovers
		else
			moveBall(ball, dt);

			if ball.Alive then -- moveBall can kill ball on bounce limit
				springStep(ball, dt); -- spring after physics so squash reacts to hits from this frame
				renderBall(ball); -- one size and CFrame write per ball per frame
			end;
		end;

		if not ball.Alive then
			table.remove(Balls, index); -- reverse loop makes this index still valid
		end;
	end;
end;

const function spawnBall(origin: Vector3, direction: Vector3, options: BallOptions?): Ball? -- per shot overrides
	const opts: BallOptions = options or {}; -- missing fields fall back to config below
	const radius = opts.Radius or BallConfig.Radius;
	const speed = opts.Speed or BallConfig.Speed;
	const length = direction.Magnitude;

	if not (length >= 1e-4 and radius > 0 and speed > 0) then
		return nil; -- nan fails every comparison, one nan would poison cframe and physics
	end;

	if #Balls >= BallConfig.MaxBalls then
		removeBall(Balls[1], "replaced"); -- oldest goes first, cap turns spam clicking into sliding window
		table.remove(Balls, 1);
	end;

	const unitDirection = direction / length; -- normalize once, reused by velocity and initial stretch axis
	const signal = Signal.new(); -- own channel per ball, listener below reacts to Bounced

	const part = Instance.new("Part");
	part.Name = "Ball";
	part.Shape = Enum.PartType.Ball; -- stays uniform: spherecast radius matches the rendered ball at rest
	part.Size = Vector3.one * (radius * 2);
	part.Anchored = true; -- moved by hand, engine physics would fight spherecast and gravity
	part.CanCollide = false; -- local visual only, no need to block players
	part.CanTouch = false; -- touched events not used, skip extra signal work
	part.CanQuery = false; -- ball must not show up in its own spherecasts or other scripts raycasts
	part.Material = Enum.Material.SmoothPlastic; -- smooth surface plus transparency reads as gummy candy
	part.Color = opts.Color or BallColors[Rng:NextInteger(1, #BallColors)]; -- random color helps follow multiple balls
	part.Transparency = 0.2; -- slightly see through, solid plastic looks cheap
	part.TopSurface = Enum.SurfaceType.Smooth;
	part.BottomSurface = Enum.SurfaceType.Smooth;

	const mesh = Instance.new("SpecialMesh"); -- Sphere scales off Part.Size, Ball shape ignores non uniform Size
	mesh.MeshType = Enum.MeshType.Sphere;
	mesh.Scale = Vector3.one; -- renderBall overwrites this every frame with squash and bulge
	mesh.Parent = part;

	const ball: Ball = {
		Part = part;

		Mesh = mesh;

		Signal = signal;

		Position = origin;

		Velocity = unitDirection * speed;

		Radius = radius;

		Gravity = opts.Gravity or BallConfig.Gravity;

		Restitution = math.clamp(opts.Restitution or BallConfig.Restitution, 0, 1); -- above 1 would add energy

		Lifetime = opts.Lifetime or BallConfig.Lifetime;

		MaxBounces = opts.MaxBounces or BallConfig.MaxBounces;

		Age = 0;

		Bounces = 0;

		Alive = true;

		Jelly = {
			Compression = -BallConfig.SpawnStretch; -- negative compression, fresh ball starts stretched along flight direction
			Velocity = 0;
			Axis = unitDirection; -- initial stretch follows motion so launch reads as squishy shot
		};
	};

	ball.Signal:Connect(function(event: string, ...: any): ()
		if event ~= "Bounced" then
			return; -- Destroyed is for outside listeners, jelly has nothing to do on it
		end;

		-- select because Signal forwards untyped varargs, casts restore real types from Fire
		const normal = select(1, ...) :: Vector3;
		const impactSpeed = select(2, ...) :: number;
		ball.Jelly.Axis = normal; -- local Y follows wall normal so squash goes into the wall
		ball.Jelly.Velocity += impactSpeed * BallConfig.JellyKick; -- harder hit gives stronger and longer wobble
	end);

	part.Parent = BallsFolder; -- parent late, half configured part never renders
	table.insert(Balls, ball);
	renderBall(ball); -- initial pose before first frame, otherwise ball flashes at origin

	return ball;
end;

const function Input(input: InputObject, gameProcessed: boolean): ()
	if gameProcessed then
		return; -- ui click is not a shot
	end;

	const inputType = input.UserInputType;
	if inputType ~= Enum.UserInputType.MouseButton1 and inputType ~= Enum.UserInputType.Touch then
		return; -- touch works for free, same viewport ray handles mouse and finger
	end;

	const camera = workspace.CurrentCamera;
	if not camera then
		return; -- camera can be nil for a moment on join or respawn
	end;


	const ray = camera:ViewportPointToRay(input.Position.X, input.Position.Y); -- one ray for mouse and touch
	const hit = workspace:Raycast(ray.Origin, ray.Direction * BallConfig.AimDistance, AimRayParams);
	const distance = if hit then hit.Distance else BallConfig.AimDistance; -- miss still has far target along ray

	const radius = BallConfig.Radius; -- local alias keeps the lines below under 120 chars
	if distance <= radius + 0.15 then
		return; -- wall closer than ball radius, spawning would put ball inside geometry
	end;

	const spawnDistance = math.min(BallConfig.SpawnOffset, distance - radius - 0.1); -- back off from close wall
	const origin = ray.Origin + ray.Direction * spawnDistance;
	spawnBall(origin, ray.Direction); -- keep aim direction, target behind spawn point cannot invert shot
end;

const function Tick(dt: number): ()
	update(math.min(dt, BallConfig.MaxStep)); -- clamp drops excess time on lag spike, slow-mo beats spring exploding
end;

UserInputService.InputBegan:Connect(Input); -- click or tap shoots toward pointer
RunService.RenderStepped:Connect(Tick); -- render stepped so jelly deforms right before frame is drawn
