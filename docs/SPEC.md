# WALKER 2.0 – ULTIMATE MILITARY WALKER SIMULATOR
## Complete Development, Immersion, Combat, Animation, Audio & Systems Overhaul

# PROJECT OBJECTIVE

I want you to transform my existing Roblox walker project into a highly detailed, immersive and fully functional military walker simulator.

This is not a request to create a new vehicle from scratch.

You have already created the vehicle model and implemented its core functionality, including:
- Vehicle model and rig.
- Mechanical movement.
- Walking animations.
- Engine system.
- Blaster weapons.
- Projectile effects.
- Overheating.
- Vehicle health.
- Destruction.
- Jumping.
- Camera and aiming.
- Futuristic interface.

I now want you to expand EVERYTHING into a much more advanced system.

The finished product should feel like a complete vehicle from a professional science-fiction game.

**IMPORTANT DEVELOPMENT RULES**

1. Preserve all existing functionality that already works.
2. Never replace a working system without understanding why it needs changing.
3. Inspect the complete project before modifying anything.
4. Reuse existing models, sounds, animations and scripts wherever appropriate.
5. Every visible interface element must have real functionality.
6. Every new system must communicate with the existing vehicle systems.
7. Do not leave placeholder functionality.
8. Do not pretend something works if it has not been tested.
9. Keep the vehicle visually consistent with its original design and reference.
10. Prioritize quality, immersion and reliability over rushing.

---

# 1. COMPLETE INTERACTIVE COCKPIT

Create a sophisticated cockpit experience that makes the player feel like they are sitting inside an advanced military machine.

## 1.1 Cockpit interior

Improve the existing cockpit without changing the overall external vehicle design unnecessarily.

Add:
- Detailed pilot seating.
- Control panels.
- Small electronic displays.
- Mechanical control components.
- Illuminated buttons.
- Warning lights.
- Display frames.
- Small ventilation components.
- Cockpit lighting.
- Appropriate cables and mechanical details.

Make the cockpit feel manufactured rather than randomly assembled.

Use consistent materials, realistic proportions and appropriate lighting.

## 1.2 Main cockpit displays

Create multiple functional displays.

**Primary display:**
- Main targeting view.
- Crosshair.
- Target identification.
- Target distance.
- Target status.
- Weapon readiness.

**Secondary display:**
- Engine condition.
- Engine temperature.
- Power output.
- Movement mode.
- Current speed.
- Jump status.

**Damage display:**
- Individual component condition.
- Overall health.
- Critical damage warnings.
- Engine damage.
- Leg damage.
- Weapon damage.

**Navigation display:**
- Direction of travel.
- Current heading.
- Grounded or airborne status.
- Nearby terrain information where available.

## 1.3 First-person cockpit

Create an optional cockpit camera.

When activated:
- Position the camera at the actual pilot's viewing position.
- Ensure the camera does not clip through cockpit geometry.
- Keep the main displays visible.
- Allow mouse aiming.
- Preserve the existing shooting system.
- Support jumping and movement.
- Add subtle movement from the walker's mechanical motion.

When switching cameras, use a smooth transition.

## 1.4 Cockpit interaction

Add functional cockpit controls.

Examples:
- Engine startup.
- Engine shutdown.
- Camera switching.
- Shield activation.
- Diagnostic display.
- Targeting mode.
- Vehicle customization access.

Buttons should have:
- Hover feedback.
- Press animation.
- Activated state.
- Disabled state.
- Appropriate sound feedback.

Controls must respect actual vehicle permissions and state.

---

# 2. ADVANCED TARGETING AND COMBAT INTERFACE

Upgrade the existing aiming system into a complete targeting interface.

## 2.1 Target acquisition

When the crosshair points at an eligible target, display:
- Targeting brackets.
- Target identification.
- Distance.
- Target condition.
- Target classification where configured.

Targeting should be smooth and should not constantly switch between objects when the crosshair moves slightly.

## 2.2 Target lock

Create a proper target-lock sequence.

Stages:

1. No target.
2. Target detected.
3. Acquiring target.
4. Lock progressing.
5. Target locked.
6. Lock lost.

Each stage should have its own interface appearance and sound.

Make lock time, range, accuracy and cancellation conditions configurable.

## 2.3 Target switching

Allow the player to switch between eligible targets.

Show a clear indication of the currently selected target.

Do not lock onto unrelated environmental objects or targets outside the configured gameplay system.

## 2.4 Weapon integration

The weapon must aim towards the actual targeting position.

Ensure:
- Crosshair direction matches projectile direction.
- Projectiles originate from the actual muzzle.
- Weapon rotation respects mechanical limits.
- Aiming remains smooth.
- Firing effects match the weapon animation.
- Recoil is subtle.
- Existing overheating functionality remains intact.

---

# 3. ADVANCED TERRAIN AND FOOT IK

Make the walker's legs interact convincingly with the environment.

## 3.1 Ground detection

Implement ground detection for both feet.

Each foot should independently determine:
- Ground height.
- Surface normal.
- Ground material.
- Whether it is grounded.
- Whether it is currently moving or planted.

## 3.2 Foot placement

When walking:
- Lift the moving foot.
- Move it forward.
- Adjust its height.
- Place it naturally on the surface.
- Keep the other foot stable.

Avoid:
- Sliding feet.
- Floating feet.
- Feet passing through the ground.
- Sudden snapping.
- Unnatural knee movement.

## 3.3 Slope adaptation

When walking on slopes:
- Adjust foot orientation.
- Adjust knee position.
- Compensate for body tilt.
- Maintain reasonable body stability.

## 3.4 Uneven terrain

Support:
- Small rocks.
- Different ground elevations.
- Sloped surfaces.
- Steps.
- Uneven terrain.

Do not attempt impossible foot placement. Add sensible limits to joint movement.

## 3.5 Surface-specific effects

Use different footstep sounds depending on the detected surface.

Add subtle:
- Dust on sand.
- Small particles on dirt.
- Metallic footstep feedback on metal.
- Ground impact feedback on concrete.

Avoid excessive particles.

---

# 4. INDIVIDUAL COMPONENT DAMAGE

Create a complete component-based damage system.

## 4.1 Component health

Track:
- Left leg.
- Right leg.
- Main body.
- Cockpit.
- Engine.
- Weapon system.
- Shield generator.

Each component should have its own maximum health and current condition.

## 4.2 Functional damage

Damage must actually affect gameplay.

Examples:

**Left leg:**
- Reduced stability.
- Altered walking animation.
- Reduced movement capability.
- Different mechanical sounds.

**Right leg:**
- Similar effects independently.

**Engine:**
- Reduced performance.
- Engine warnings.
- Different sound.
- Possible emergency shutdown at critical condition.

**Weapon:**
- Weapon warnings.
- Reduced availability.
- Possible temporary malfunction.

**Cockpit:**
- Screen interference.
- Warning indicators.
- Damaged display effects.

**Shield generator:**
- Reduced shield capacity.
- Longer recharge time.
- Possible shield failure.

## 4.3 Visual damage

Use progressive visual damage.

As components lose condition:
- Armor changes appearance.
- Smoke becomes visible where appropriate.
- Sparks appear occasionally.
- Warning lights activate.
- Damaged components visibly change.

Keep effects attached to the correct component.

---

# 5. ENERGY SHIELD SYSTEM

Create an advanced defensive shield.

## 5.1 Controls

Add a configurable shield activation control.

## 5.2 Shield behaviour

Implement:
- Activation.
- Deactivation.
- Energy consumption.
- Energy regeneration.
- Maximum energy.
- Cooldown.
- Depletion.
- Damage absorption.

## 5.3 Visual effects

Create:
- A subtle shield barrier.
- Brief impact ripples.
- Energy distortion.
- Controlled glow.
- Different effects for strong and weak shields.

## 5.4 Shield interface

Display:
- Current shield energy.
- Shield condition.
- Active or inactive state.
- Recharge state.
- Shield failure warning.

Connect shield performance to component damage.

---

# 6. ADVANCED MOVEMENT MODES

Create several properly differentiated movement modes.

## Walking

- Slow movement.
- Heavy steps.
- Deliberate foot placement.
- Low body movement.
- Realistic mechanical sounds.

## Standard movement

- Normal movement speed.
- Balanced animations.
- Responsive controls.

## Fast movement

- Faster steps.
- Increased movement speed.
- More pronounced mechanical movement.
- Increased engine sound intensity.
- Slightly stronger camera feedback.

## Crouch

Add a dedicated crouch control.

When crouching:
- Lower the body.
- Bend the legs.
- Adjust the camera.
- Reduce movement speed.
- Maintain aiming functionality.
- Prevent conflicting walking animations.

## Movement transitions

Transitions must be gradual.

Do not instantly switch between animation states.

Make sure movement modes remain compatible with jumping, aiming and terrain adaptation.

---

# 7. ADVANCED JUMPING SYSTEM

Expand the existing jump system.

Keep SPACEBAR as the jump key.

## Jump preparation

- Briefly compress the legs.
- Lower the body.
- Adjust the joints.
- Play a mechanical preparation sound.

## Takeoff

- Extend the legs.
- Lift the walker.
- Activate the airborne state.
- Add subtle dust and mechanical effects.

## Airborne movement

- Disable normal walking animation.
- Position the legs naturally.
- Keep the body reasonably stable.
- Maintain camera tracking.

## Landing

- Detect actual ground contact.
- Bend the legs.
- Absorb the landing.
- Add dust.
- Play a landing sound.
- Return to the appropriate movement state.

## Jump restrictions

Prevent jumping when:
- Engine is offline.
- Vehicle is destroyed.
- Vehicle is already airborne.
- Jump cooldown is active.
- Critical damage makes jumping unavailable.

Allow damaged legs to affect jump performance.

---

# 8. ADVANCED ENGINE AND POWER MANAGEMENT

Create a detailed engine system.

## Startup sequence

The startup sequence should be animated and synchronized.

1. Pilot activates startup.
2. Cockpit screens illuminate.
3. Electrical systems activate.
4. Engine begins powering up.
5. Engine audio gradually increases.
6. Mechanical components activate.
7. Vehicle status changes to operational.
8. Pilot lock activates.

## Shutdown sequence

1. Vehicle stops accepting movement input.
2. Engine begins winding down.
3. Mechanical components settle.
4. Cockpit displays power down.
5. Vehicle enters standby.
6. Pilot lock releases.

## Engine monitoring

Track:
- Engine temperature.
- Power state.
- Engine condition.
- Operational status.
- Current load.

## Engine overheating

When the engine becomes too hot:
- Display warnings.
- Increase ventilation effects.
- Alter engine audio.
- Reduce performance if configured.
- Prevent unsafe operation.

---

# 9. EMERGENCY AND CRITICAL DAMAGE MODE

Create a complete emergency interface.

Activate automatically when the vehicle reaches configurable critical thresholds.

Include:
- Red emergency interface.
- Warning lights.
- Critical alarms.
- Damaged system identification.
- Engine condition warnings.
- Weapon condition warnings.
- Shield failure warnings.
- Cockpit interference.

Different emergencies should display different messages.

Examples:

ENGINE FAILURE
LEFT LEG DAMAGED
WEAPON SYSTEM OFFLINE
SHIELD GENERATOR FAILURE
CRITICAL VEHICLE DAMAGE

Do not show warnings for systems that are actually functioning normally.

---

# 10. PILOT IDENTIFICATION AND VEHICLE DESIGNATION

Create a military-style identification system.

Display:
- Pilot username.
- Display name.
- Vehicle designation.
- Model classification.
- Vehicle serial number.
- Operational status.
- Engine status.
- Weapon status.

Allow authorized administrators to configure vehicle designations.

Example:

UNIT DESIGNATION: AT-RT
PILOT: PlayerName
CLASSIFICATION: LIGHT RECONNAISSANCE
STATUS: OPERATIONAL
ENGINE: ONLINE
WEAPONS: READY

Use actual player and vehicle information.

---

# 11. PILOT STATISTICS AND EXPERIENCE

Create a persistent pilot statistics system.

Track:
- Total distance travelled.
- Total piloting time.
- Total jumps.
- Total shots fired.
- Successful hits.
- Damage received.
- Damage dealt.
- Vehicles destroyed where applicable.
- Deployments.
- Completed missions where applicable.

## Statistics interface

Create a dedicated panel with:
- Current session.
- Lifetime statistics.
- Pilot experience.
- Recent activity.

## Experience system

Create a simple progression system.

Experience can be earned through legitimate gameplay activities.

Display:
- Current level.
- Current experience.
- Experience needed for next level.
- Progression history.

Prevent duplicate awards and server-side manipulation.

Use DataStoreService with safe saving, retry handling and sensible rate limits.

---

# 12. COMPLETE VEHICLE CUSTOMIZATION

Create a dedicated customization interface.

## Appearance

Allow authorized players to modify:
- Primary armor colour.
- Secondary armor colour.
- Accent colour.
- Markings.
- Decals.
- Cosmetic attachments.
- Light colours.

## Presets

Include:

1. Standard military.
2. Reconnaissance.
3. Heavy combat.
4. Experimental.
5. Veteran.
6. Training.
7. Custom.

## Preview

Before applying changes:
- Display the vehicle preview.
- Allow colour selection.
- Show selected attachments.
- Provide an apply button.
- Provide a reset button.

Customization must replicate correctly to other players.

Validate all selections on the server and prevent unauthorized changes.

---

# 13. DEPLOYMENT AND STORAGE

Create an immersive deployment system.

## Deployment

When a walker is deployed:
- Position it correctly.
- Animate its mechanical legs.
- Activate electrical systems.
- Power on the engine.
- Activate cockpit displays.
- Complete the operational sequence.

## Storage

When stored:
- Ensure the pilot has exited safely.
- Power down systems.
- Play the shutdown sequence.
- Return the walker to its storage state.
- Clean up temporary effects.

Prevent multiple copies of the same deployed vehicle where inappropriate.

---

# 14. ADVANCED DESTRUCTION

Create a complete destruction sequence connected to component damage.

Include:
- Mechanical failure.
- Smoke.
- Sparks.
- Damaged armor.
- Engine shutdown.
- Emergency alarms.
- Cockpit shutdown.
- Pilot release.

Different damage conditions should produce different visual outcomes.

Make destruction cinematic without causing unnecessary performance problems.

Clean up temporary debris and effects.

---

# 15. COMPLETE FUTURISTIC USER INTERFACE

The UI should look like a sophisticated military operating system.

## Design language

Use:
- Dark transparent backgrounds.
- Angular panels.
- Technical borders.
- Subtle cyan and green accents.
- Red emergency indicators.
- Small military-style labels.
- Consistent typography.
- Animated status indicators.

## Main HUD

Display:
- Health.
- Heat.
- Shield.
- Engine.
- Movement speed.
- Movement mode.
- Jump status.
- Crosshair.

## Targeting HUD

Display:
- Target identity.
- Distance.
- Target lock.
- Lock progress.
- Target condition.

## Diagnostics

Display:
- Individual component condition.
- Engine diagnostics.
- Weapon diagnostics.
- Shield diagnostics.
- Critical warnings.

## Additional menus

Create:
- Cockpit.
- Statistics.
- Customization.
- Vehicle diagnostics.
- Deployment interface.
- Settings.

## Interface quality

Every interface must:
- Scale correctly at different resolutions.
- Remain readable.
- Avoid overlapping.
- Support smooth animations.
- Update from real vehicle data.
- Clean itself up when leaving the vehicle.

---

# 16. COMPLETE AUDIO SYSTEM

I want audio to be a major part of the experience.

Do not treat sounds as an afterthought.

Create an organized audio library.

## Engine

- Startup.
- Idle.
- Acceleration.
- Shutdown.
- Engine failure.
- Emergency shutdown.
- Cooling.

## Movement

- Left footstep.
- Right footstep.
- Mechanical joints.
- Hydraulic movement.
- Crouching.
- Jump preparation.
- Takeoff.
- Landing.
- Terrain-specific footsteps.

## Combat

- Blaster firing.
- Weapon charging.
- Weapon cooling.
- Target acquisition.
- Target lock.
- Target loss.
- Shield activation.
- Shield impact.
- Shield depletion.

## Damage

- Armor impact.
- Mechanical damage.
- Sparks.
- Engine warning.
- Critical damage.
- Component failure.
- Destruction.

## Cockpit

- Interface activation.
- Button interaction.
- Menu navigation.
- Warning notifications.
- System confirmation.
- System failure.

## Audio quality

- Use original sound assets.
- Avoid placeholder IDs.
- Avoid clipping.
- Avoid repetitive audio spam.
- Use appropriate 3D positioning.
- Use appropriate volume and rolloff.
- Synchronize sounds with animations.
- Make continuous sounds loop seamlessly.

Generate real audio files when possible. If direct audio generation is unavailable, provide executable generation scripts and clearly explain the remaining import steps.

---

# 17. NEW SYSTEM: ENVIRONMENTAL INTERACTION

I also want the walker to interact with the environment.

Examples:
- Footsteps create appropriate ground effects.
- Heavy landings create dust.
- Nearby small decorative objects can react to movement.
- Water surfaces can create splashes.
- The walker can produce subtle environmental lighting.
- Ground contact should look convincing.

Make environmental effects configurable and performance-friendly.

Do not introduce unnecessary destruction of map structures.

---

# 18. NEW SYSTEM: VEHICLE DIAGNOSTICS AND MAINTENANCE

Create an advanced diagnostics menu.

The pilot should be able to inspect:
- Engine condition.
- Leg condition.
- Weapon condition.
- Shield condition.
- Cockpit condition.
- Overall vehicle condition.

Add a maintenance mode.

In maintenance mode:
- Show damaged components.
- Display repair requirements.
- Display current system condition.
- Show whether the vehicle is operational.

If a repair mechanic is implemented, make sure repairs require valid permissions or gameplay resources.

Do not allow players to bypass damage through client-side changes.

---

# 19. NEW SYSTEM: PILOT SETTINGS

Create a dedicated settings menu.

Allow players to adjust:
- Mouse sensitivity.
- Camera distance.
- Camera height.
- Camera smoothing.
- Cockpit camera preference.
- UI scale.
- UI opacity.
- Sound volume.
- Visual effect intensity.
- Camera shake intensity.

Settings should be saved appropriately for the player.

Do not allow settings to override important server-controlled gameplay restrictions.

---

# 20. NEW SYSTEM: MULTIPLAYER VEHICLE INTERACTION

Make the walker work properly in multiplayer.

Other players should be able to:
- See the walker moving.
- See its animations.
- Hear appropriate sounds.
- See weapon effects.
- See shield effects.
- See visible damage.
- See its deployment and destruction.
- Identify its pilot.

Prevent:
- Multiple pilots controlling one walker.
- Unauthorized engine controls.
- Unauthorized customization.
- RemoteEvent abuse.
- Client-controlled health changes.
- Duplicate vehicle ownership.

Make replication efficient.

---

# 21. NEW SYSTEM: MISSION AND OPERATIONAL MODES

Create a foundation for different operational modes.

Examples:

**Reconnaissance**
- Focus on mobility.
- Target identification.
- Navigation.
- Scanning.

**Combat**
- Full weapon functionality.
- Targeting.
- Shield.
- Damage monitoring.

**Training**
- Basic controls.
- Movement demonstrations.
- Jump practice.
- Weapon tutorials.

**Maintenance**
- Vehicle diagnostics.
- Component inspection.
- Repair interface.

These modes should modify the interface and operational availability where appropriate.

Do not create fake mission objectives or artificial statistics.

---

# 22. TECHNICAL ARCHITECTURE

Before making changes, inspect the complete existing project.

Map:
- Model hierarchy.
- Scripts.
- ModuleScripts.
- RemoteEvents.
- RemoteFunctions.
- Attachments.
- Constraints.
- Animations.
- Sound assets.
- UI.
- Vehicle state management.

Create a project architecture document before implementation.

Suggested modules:

- VehicleController
- MovementController
- TerrainController
- JumpController
- CameraController
- WeaponController
- TargetingController
- EngineController
- ShieldController
- DamageController
- DeploymentController
- CustomizationController
- StatisticsController
- CockpitController
- VehicleUIController
- AudioController
- DiagnosticsController
- SettingsController
- MissionController

These are suggestions, not instructions to duplicate existing functionality.

## Server and client separation

Client:
- Camera.
- UI.
- Input.
- Local visual effects.
- Local interface animations.

Server:
- Vehicle ownership.
- Health.
- Damage.
- Engine state.
- Jump validation.
- Important movement validation.
- Weapon validation.
- Statistics.
- Customization validation.
- Exit restrictions.

All RemoteEvents must validate:
- Player permissions.
- Vehicle ownership.
- Current vehicle state.
- Request frequency.
- Valid input values.

## State management

Create a consistent vehicle state system.

Possible states:

- STORED
- DEPLOYING
- STANDBY
- STARTING
- OPERATIONAL
- MOVING
- CROUCHING
- JUMPING
- AIRBORNE
- LANDING
- OVERHEATING
- DAMAGED
- EMERGENCY
- SHUTTING_DOWN
- DESTROYED

Make sure invalid state transitions are rejected.

For example:
- A destroyed vehicle cannot start its engine.
- A stored vehicle cannot fire weapons.
- A vehicle cannot jump while already airborne.
- A pilot cannot exit while the engine is online.
- A damaged weapon cannot operate normally if its condition prevents firing.

Avoid having multiple scripts independently deciding the same vehicle state.

---

# 23. PERFORMANCE AND QUALITY

The project should remain performant even with several walkers active.

Pay attention to:
- Physics constraints.
- Animation updates.
- Terrain raycasts.
- Projectile cleanup.
- Particle emitters.
- Sound instances.
- UI updates.
- RemoteEvent traffic.
- DataStore requests.
- Temporary objects.

Use efficient update frequencies.

Do not run expensive calculations unnecessarily every frame.

Clean up:
- Connections.
- Temporary effects.
- Sounds.
- Projectiles.
- UI.
- Animations.
- Destroyed vehicle references.

---

# 24. COMPLETE QUALITY ASSURANCE

Create a testing checklist and test every system.

Test:

**Cockpit**
- Entering and exiting.
- Camera switching.
- Display updates.
- Button functionality.

**Movement**
- Walking.
- Fast movement.
- Crouching.
- Jumping.
- Terrain adaptation.

**Combat**
- Aiming.
- Targeting.
- Locking.
- Shooting.
- Overheating.

**Defence**
- Shield activation.
- Shield depletion.
- Regeneration.
- Shield failure.

**Damage**
- Component damage.
- Visual changes.
- Functional consequences.
- Destruction.

**Engine**
- Startup.
- Idle.
- Shutdown.
- Temperature.
- Exit restrictions.

**Persistence**
- Statistics saving.
- Customization saving.
- Settings saving.

**Multiplayer**
- Ownership.
- Replication.
- Multiple walkers.
- Player departure.
- Respawning.

Do not mark features complete merely because the UI appears.

---

# 25. IMPLEMENTATION PHASES

This project is large. Work in the following phases.

### PHASE 1 – Project inspection and architecture
Inspect the existing project, document its structure and identify potential conflicts.

### PHASE 2 – Core vehicle improvements
Implement terrain adaptation, movement modes, jumping improvements and engine management.

### PHASE 3 – Cockpit and interface
Implement cockpit, cameras, displays, targeting and diagnostics.

### PHASE 4 – Combat and defence
Implement target lock, shield, component damage and combat integration.

### PHASE 5 – Immersion and audio
Implement animations, environmental interaction, original audio and deployment sequences.

### PHASE 6 – Customization and persistence
Implement statistics, experience, customization and player settings.

### PHASE 7 – Multiplayer and optimization
Implement validation, replication, performance improvements and cleanup.

### PHASE 8 – Final testing
Test every feature and all important interactions.

After each phase:
- Save the project.
- Check for errors.
- Test the new functionality.
- Verify existing functionality still works.
- Update the implementation checklist.

Do not move forward while critical errors from the previous phase remain unresolved.

---

# 26. FINAL DELIVERY

Deliver:

1. Complete updated Roblox project.
2. All updated scripts.
3. All new ModuleScripts.
4. All UI elements.
5. All new models and assets.
6. All original generated audio files.
7. All animations and configuration files.
8. Installation instructions.
9. Testing instructions.
10. Architecture documentation.
11. A complete feature checklist.
12. A list of anything that could not be implemented or tested.

For each feature, classify it as:

- COMPLETE AND TESTED.
- IMPLEMENTED BUT NOT FULLY TESTED.
- PARTIALLY IMPLEMENTED.
- NOT IMPLEMENTED.

Never claim a feature is tested without actually testing it.

---

# FINAL VISION

The finished walker should feel like a complete, believable, advanced military machine.

I want the player to experience the entire process:

1. Deploying the walker.
2. Watching its mechanical deployment animation.
3. Entering the cockpit.
4. Seeing the pilot identification system activate.
5. Watching the cockpit screens power on.
6. Starting the engine.
7. Hearing the complete startup sequence.
8. Switching between cockpit and external cameras.
9. Walking across different terrain.
10. Crouching and jumping.
11. Aiming and locking onto eligible targets.
12. Operating the weapon systems.
13. Activating defensive shields.
14. Monitoring vehicle diagnostics.
15. Experiencing component-specific damage.
16. Entering emergency mode.
17. Customizing the walker.
18. Tracking pilot progression.
19. Shutting down the vehicle.
20. Exiting the cockpit.

Everything should be interconnected.

The cockpit must reflect the actual vehicle state. The sounds must match the animations. The animations must match the movement. Damage must affect functionality. The interface must communicate what the vehicle is doing.

**I do not want 25 disconnected features. I want ONE complete vehicle simulator where every system works together.**

Take the time necessary to build this properly. Quality, stability, visual polish and immersion are more important than speed.