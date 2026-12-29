# RS Airbags 1.0.20

Free, full-source pneumatic air suspension and hydraulic-style Show mode for FiveM by RealitySucksRP. This is an air-ride suspension resource, not a crash-safety airbag system.

## Features

- Smooth adjustable ride height in Street mode and upward hydraulic-style bouncing in Show mode.
- Automatic lowering after a stationary driver exits and restoration of the saved driving height on entry.
- Configurable vehicle-specific parking heights and Bagged, Drive and Lift presets.
- Light gray pneumatic mist and synchronized air-release sound effects.
- One kit per vehicle, in-car installation cinematic, local voice announcements and authorized mechanic removal.
- Server-side purchased-vehicle verification and persistent installation and ride height using resource KVP storage.
- Configurable keyboard bindings and optional target integration.

## Getting started

See [INSTALL.md](INSTALL.md) for setup, inventory item definitions, ownership provider requirements, controls and troubleshooting.

OneSync is required. Qbox, QBCore and ESX use their supported ownership and inventory integrations. Frameworkless use requires a trusted ownership provider and supported inventory. GTA V Legacy and Enhanced are declared in the manifest; check asset availability and behavior on your game build. Do not install multiple suspension controllers on the same vehicle.

**Controls:** UP raise/bounce, DOWN lower, J cycle presets, `/airbagstyle street`, `/airbagstyle show`. Authorized mechanics: `/installairbags`, `/removeairbags`. Diagnostics: `/airbagstatus`, `/airbagtrace`.

Keep the resource folder named `rs-airbags`. Start the framework, inventory and ownership providers before `ensure rs-airbags`.

## License

Code and documentation: MIT, see [LICENSE](LICENSE). No asset escrow. Voice assets are documented separately in [audio/voices/README.txt](audio/voices/README.txt).
