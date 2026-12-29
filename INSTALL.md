# RS Airbags 1.0.20 — Installation and server configuration

Pneumatic four-corner air-ride suspension. This is **not** a crash-safety airbag system. One inventory kit installs the complete suspension on one vehicle. This resource does not sell items or debit cash: your store resource handles purchases and stock. Installation consumes the kit once after the server authorizes a timed installation.

## 1. Resource setup

- OneSync required. No new database tables, no external bridge, no RS LS Customs dependency. Start your framework, inventory, ownership provider (Qbox: qbx_vehicles; QB/ESX: oxmysql) and optional target resources first, then `ensure rs-airbags`.
- Full source release. Back up your existing folder and replace it with the supplied `rs-airbags` folder. Merge custom config values before restarting. Keep the resource name unchanged for KVP persistence.
- Copy `images/rs_airbag_kit.png` into your inventory's image directory (ox: `web/images`; QB: `html/images`; QS: consult your installed version).
- Purchased-vehicle verification and kit installation are mandatory. No all-vehicles or LS Customs state-bag bypass exists.

## 2. Register the item (choose one inventory)

### ox_inventory (including Qbox with ox_inventory)

Add to `ox_inventory/data/items.lua` inside the returned items table:

```lua
['rs_airbag_kit'] = {
    label = 'Pneumatic Airbag Kit',
    weight = 4500,
    stack = true,
    close = true,
    consume = 0, -- REQUIRED: rs-airbags consumes the kit only after successful install
    description = 'Complete four-corner pneumatic air-ride suspension kit.',
    client = { image = 'rs_airbag_kit.png', export = 'rs-airbags.useAirbagKit' }
},
```

### QBCore with QB inventory (or compatible QS adapter)

Add to `qb-core/shared/items.lua` inside the items table:

```lua
['rs_airbag_kit'] = {
    name = 'rs_airbag_kit', label = 'Pneumatic Airbag Kit', weight = 4500,
    type = 'item', image = 'rs_airbag_kit.png', unique = false,
    useable = true, shouldClose = true,
    description = 'Complete four-corner pneumatic air-ride suspension kit.'
},
```

The resource registers the usable item on QBCore/Qbox/ESX when ox_inventory is not active. ESX without ox requires registering the item in your ESX inventory's item registry/database, using `rs_airbag_kit` as the name, label and weight conventions appropriate to your ESX version. QS works only when its installed framework adapter supplies the expected item-count/remove APIs; custom inventory providers are not automatically supported. Standalone without a supported inventory deliberately rejects player item installation. Standalone with ox may use the ox item definition. Optional ACE mechanic permission is `rs.airbags.mechanic`.

## 3. Add to a store

These are examples, not patches to your store. Merge into the existing product list; match the schema of your installed store version. Restart/reload the inventory and store as required. Example price $25,000 in-game, adjustable.

### ox_inventory `data/shops.lua`

Inside a selected shop's `inventory` list:

```lua
{ name = 'rs_airbag_kit', price = 25000 },
```

### rs-rpmarket / rs-zombiemart (original Car-Parts example)

```lua
{ id = 'rs_airbag_kit', top = '1.50', height = '14.5', label = 'Pneumatic Airbag Kit', price = 25000, type = 'Car-Parts' },
```

### rs-blackmarket (original vehicle_mods example)

```lua
{ name = 'rs_airbag_kit', label = 'Pneumatic Airbag Kit', price = 25000, stock = 5 },
```

For QB shops and other stores, use that shop's existing product-entry schema and the same registered item name. A custom item list alone cannot register the inventory item. Shop payments, ownership of stock and resale proceeds remain the store's responsibility. No seller commission or player shop is provided by rs-airbags.

## 4. Installation and controls

Sit in the **driver seat** of a stopped, networked purchased automobile, then use the kit from inventory. The default five-second installation plays an upper-body hotwiring-style animation and displays a front-facing interior camera, hand tools, optional local voice announcements and a small built-in progress bar; it does not require an external progress resource or NUI focus. Press X to cancel, or exit the vehicle. Movement, seat changes, death, vehicle loss or failed server validation cancel the action before consumption. Acceleration and steering controls are suppressed during the bar without freezing the vehicle or changing its ignition. Optional target shortcuts work only when the target provider supports targeting from inside the driver seat. The server reserves the vehicle and independently verifies driver seat, speed, routing bucket, life, ownership, job, item possession and elapsed time before consuming one kit. Self-install is restricted to a verified purchased vehicle belonging to your current character. Authorized mechanics must also sit in the driver's seat of a verified purchased customer vehicle. NPC, rental and job vehicles without a matching owned-vehicle record are rejected. Mechanics can use `/installairbags` or `/removeairbags`; removal still works beside the vehicle and does not refund the kit. With `Config.MechanicRequiresItem = false`, a permitted mechanic can install from shop supplies, without a player kit. `ConsumeOnInstall = false` still requires possession unless the mechanic supply exception applies. Trusted server shop exports remain separate and unchanged.

- Hold UP: lift (negative height, limit -0.085).
- Hold DOWN: lower (positive height, limit +0.065).
- `/airbagstyle street` (default): smooth LS Customs-style visual stance without chassis impulses. UP/DOWN and J work normally; light pneumatic mist and sound are retained.
- `/airbagstyle show`: same smooth DOWN lowering as Street; hold or repeatedly tap UP to bounce, including at maximum lift. Upward force pauses while airborne, tilted, too fast, or without network control, and resumes when eligible while UP is held. No separate hop command. Style is session-local; `/airbagstyle` toggles it.
- J: cycle presets. Explicit commands: `/rsairbags_cycle bagged`, `/rsairbags_cycle drive`, `/rsairbags_cycle lift`.
- Change keyboard bindings in FiveM Settings > Key Bindings. No default controller binding added (D-pad can conflict with other resources).
- `SetVehicleSuspensionHeight` is a visual stance native; collision geometry is not lowered by it. The existing separate chassis-force effects are optional. Mist/sound, force tuning, and exact stance behavior must be checked on the actual game build.

## 5. Purchased vehicle identity and persistence

The resource saves each server-accepted height immediately in its own KVP namespace. It does not change garage SQL, vehicle properties, bank balances or other tuning parts. Parked and streamed vehicles are tracked independently of the driver. The client retries hydration after late plate assignment and reapplies stance if garage properties overwrite it. Restoring saved stance does not intentionally play pneumatic force effects.

- Qbox: uses `qbx_vehicles:GetVehicleIdByPlate` and `GetPlayerVehicle`, checking owner, model and plate. Uses vehicle ID + model as the saved key.
- QBCore: uses oxmysql with standard `player_vehicles` columns `id`, `citizenid`, `plate`, `vehicle`, `hash`. Uses row ID + model.
- ESX: uses oxmysql with standard `owned_vehicles` columns `owner`, `plate`, `vehicle`. Uses owner + plate + model because stock ESX lacks an immutable ID. Plate or owner changes need explicit migration.
- Standalone without a framework: a trusted server-side garage or purchase resource must bind verified purchased entities, with a stable ID and owner license identifier. No ownership provider means no installation.

Default automatic mode checks a server-side ownership record matching the entity plate/model, and prevents a second live entity from claiming the same resolved identity. It cannot cryptographically distinguish a cloned plate/model from the genuine vehicle, especially if the clone appears first. For stronger identity, enable `Config.Ownership.RequireTrustedBinding = true` and allowlist only trusted garage/shop server resources in `Config.Ownership.TrustedResources`. The trusted resource must call the following after spawning a purchased vehicle and assigning its plate (using its own server-owned purchase record, NEVER client data):

```lua
exports['rs-airbags']:BindPurchasedVehicle(netId, stableVehicleId, ownerIdentifier)
```

Qbox/QB IDs must match the database row ID; owner identifiers are citizen IDs for QB/Qbox, ESX identifiers for ESX, and license identifiers for frameworkless standalone. Rebind live vehicles after an rs-airbags restart in strict/standalone mode. This optional integration is not bundled into an external garage. Default framework mode needs no garage changes for stable standard identities. Custom databases, fake plates and unusual garage implementations need their own adapter. KVP survives ordinary restarts; deleting resource KVP/server data or changing resource name is not supported persistence. Existing RS LS Customs kits are not automatically imported. Use only one suspension controller per vehicle. If another workshop resource also installs air suspension, use its compatibility guard or avoid installing both systems. Stop competing suspension resources when troubleshooting.

Trusted optional server installers can use `InstallOnVehicle(netId)` and `RemoveFromVehicle(netId)` after validating shop transactions; they require an allowlisted calling resource and current verified ownership. `IsInstalled(netId)` reads the server record. The resource does not charge money through these exports.

No website/API runtime dependency. Suspension uses the Cfx height native rather than changing the vehicle's handling.meta or stock suspension mod slot.

## 6. Live diagnostics

**Automatic parking:** `Config.AutoPark.Enabled` defaults to true. After a stationary driver exit, the suspension lowers over 4500 ms, then restores the remembered driving height over 3500 ms on entry. `ModelHeights = { sultan = 0.055 }` illustrates an optional model override; this is not a measured fitment. The default uses `Config.Airbags.MaxHeight`, and no model is automatically measured for ground clearance. Disable automatic parking if another suspension resource owns the vehicle. Use `/airbagtrace` from the driver seat to record a 20-second F8 trace. The trace shows the publishing resource/version, native height, driving target, parked state and native write paths. Run `/airbagstatus` before and after. Do not clear KVP data or start multiple copies of this resource.

Optional read-only diagnostic permission in `server.cfg` (choose your existing principal):

```cfg
add_ace group.admin rs.airbags.test allow
```

`/airbagstatus` prints client native height, target height, animation and control status in F8; authorized users also see server-authoritative installed state, target height, mode, network owner, driver status, item count, pending install, dirty persistence flag (normally false with immediate writes), framework, purchased status and saved identity key. The client also prints the session bounce counter, last bounce status, elapsed time since last eligible impulse attempt and current key holds. Run repeatedly after each action. No item-grant or payment bypass command is included. Test using your current character and an expendable vehicle with a unique stable plate before deploying to a public server.

## 7. Cinematic and audio

The default camera is a front-facing interior close-up (84° FOV). No editor commands are needed for normal installation. The hotwire animation and local hand props are retained. The newer DLC props may be absent on older Legacy builds; unavailable props are skipped and the animation uses a bounded fallback. If the camera cannot render, installation cancels before kit consumption. Interior clipping varies by model.

The ten bundled OGG announcements play locally, using a matching install/activation pair selected randomly or by `Config.Voice.Voice` (1–5). `Config.Voice.Volume` controls loudness; `Enabled` disables voice playback; `PreviewCommand` controls `/airbagvoice install 1` and `/airbagvoice active 1` (indices 1–5). The activation clip requires server confirmation. No external API or NUI focus. Audio provenance, replacement instructions and redistribution considerations are documented in `audio/voices/README.txt`.

Optional model-specific editor: grant `add_ace group.admin rs.airbags.editor allow`, then use `/airbagedit` in a stopped driver's seat. No kit is used. Preview expires after two minutes. Commands (chat slash or F8 without slash):

| Command | Function |
|---|---|
| `airbagadjust pause` / `resume` | Pause or resume the preview animation |
| `airbagadjust pose 0.30` | Select pose 0–0.99 |
| `airbagadjust cam y 0.05` | Move camera farther away |
| `airbagadjust aim z -0.05` | Aim down |
| `airbagadjust left x 0.01` | Adjust left prop (right works too) |
| `airbagadjust right rz 5` | Rotate tool |
| `airbagfov 84` | Set field of view |
| `airbagadjust status` | Inspect profile in F8 |
| `airbagadjust reset` / `save` / `cancel` | Reset working profile, persist per model, or close |

The axes are vehicle-relative for camera/aim, hand-bone relative for props. Appending `set` makes an offset absolute. Profiles are stored separately in server KVP and shared by vehicles of the same model.

## 8. Compatibility and troubleshooting

Enhanced and Legacy are declared in the manifest; native behavior and asset availability depend on the actual game build. Qbox requires qbx_vehicles for the normal ownership path; QB and ESX use oxmysql and their standard schemas. Frameworkless deployment requires an allowlisted trusted ownership provider and supported inventory. Strict server state-bag policy may be evaluated by server owners separately: do not enable it globally without checking other resources. Client state bags are cosmetic replication, not proof of ownership or inventory. Default matching of plate/model is not clone-proof; strict binding is recommended for hostile environments. See section 5. KVP and inventory are not a single atomic cross-provider transaction; an abrupt server failure between removal and saving can require manual reconciliation.

- Item missing: register item and image, restart inventory as required, confirm correct server player ID and grant one kit.
- Camera unavailable: check F8 cinematic messages, ensure no other camera owns the view, and use `/airbagedit` for preview.
- Missing voice: check `audio/voices/` contains all ten OGGs and restart the resource.
- Stance not restoring: inspect `/airbagstatus`, verify garage uses the same persistent purchased identity and stop competing suspension scripts.
- Show stops pushing: check ground contact, network control, tilt, speed, and bounce diagnostic.

## 9. Removal and reinstall

Use `/removeairbags` as an authorized mechanic or grant `add_ace group.admin rs.airbags.mechanic allow`. Stand beside the vehicle or use the command inside it. Removal restores stock height and clears saved installation, with no refund or item return. A new kit can then be installed normally.

## 10. Pre-deployment checks

On a private development server, check purchase/debit/one item, in-car installation, cancel/exit/death, duplicate attempts, unowned/other-owner vehicles, Street/Show and all presets, parked stance, two vehicles, garage retrieval, resource/server restart, observer synchronization, mechanic removal and reinstall, voice pairs, and camera/prop cleanup. Verify strict binding if enabled. Retain KVP backups. Do not use a public server to test malformed events. No live guarantee across every framework or garage implementation is implied.

Manual motion troubleshooting: `/airbagtrace` now reports `keys`, `sent`, `ack`, `echoes`, `actor`, and `packet`. If moving the suspension produces `keys=0` and no `manual-frame` writes, check key bindings and other active suspension resources; this trace does not itself identify external native writers.

**Air-release mist:** `Config.Particles.VisualIntervalMs` controls only the visual puff rate. `Scale` and `Alpha` control puff size and opacity; equal RGB values keep the intended tint neutral gray. `Effect` defaults to `ent_sht_steam`. Existing sounds use their original cadence.
