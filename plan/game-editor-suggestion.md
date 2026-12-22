# Using the web editor to author native game assets

Use the browser as a game editor and JSON as the shared asset format.
The editor saves a file on disk through Express. The native game reads
that file directly with Jacket's `Extensions/Assets`. A shipped game only
needs its executable and packaged assets.

## Try it with Metals today

The [Metals web editor](../wasm-project/metals/README.md) currently saves
`wasm-project/metals/material.json`. Native Metals loads `material.json`
from its working directory first, then looks beside the executable.

1. Start the web editor, adjust the material and click **Save**.
2. Open a second terminal at the repository root.
3. Launch the native executable with the editor folder as its working directory.

On Windows with PowerShell, run

```powershell
Set-Location wasm-project/metals
& ../../.build/metals.exe
```

On Linux, run

```sh
cd wasm-project/metals
../../.build/metals
```

These commands assume the native executable has been built and the shaders
have been staged under `.build/assets/`. Each launch reads the latest save.
If the browser runs against a remote development server, the file lives on
that server. The native game needs access to the same filesystem or a copy
of the saved asset.

## Recommended architecture

For a game, keep the authoritative JSON alongside the other source assets.
That gives both the editor and the native build a stable location for the
material, independent of the editor's build output.

```text
             Web editor
          WASM + Tweakpane
                 │
            Save button
                 │
            Express POST
                 ▼
   examples/assets/metals/material.json
            │             │
      Express GET     Local file read
            ▼             ▼
        Web editor     Native game
        load_asset()   load_asset()
```

### Proposed repository layout

```text
WGPU-jai-examples/
├── examples/
│   ├── assets/
│   │   └── metals/
│   │       ├── vertex.wgsl
│   │       ├── steel.wgsl
│   │       └── material.json       ← version-controlled source
│   └── metals/
│       ├── main.jai
│       ├── materials.jai
│       └── persistence.jai
├── wasm-project/
│   └── metals/
│       ├── server.mjs
│       └── target/
└── .build/
    ├── metals.exe
    └── assets/
        └── metals/
            └── material.json       ← packaged copy
```

The existing [build_all.jai](../build_all.jai) copies `examples/assets`
into `.build/assets`. Adding the JSON to the source directory lets it travel
with the shaders during asset staging.

### Shared Jai API

Change the path in [persistence.jai](../examples/metals/persistence.jai)
for both platforms. Keep the existing typed settings, validation and
serialization code shared.

```jai
Assets :: #import "Extensions/Assets";
mui    :: #import "Microui_WGPU";
Json   :: #import "Extensions/Json";

METALS_SETTINGS_PATH :: "assets/metals/material.json";
```

Both the editor and the game load the same relative path.

```jai
bytes, ok := Assets.load_asset(METALS_SETTINGS_PATH);
if !ok return false;
defer array_free(bytes);
```

The editor serializes the current settings when the user clicks **Save**.

```jai
json := Json.to_json(settings, pretty = true);
defer free(json);
return mui.post_json(METALS_SETTINGS_PATH, json);
```

### Express routes

Update [server.mjs](../wasm-project/metals/server.mjs) to resolve the
source file relative to the server module. Register both routes before
the static file middleware so the browser always reads the source version.

| Request | Physical file |
| --- | --- |
| `GET /assets/metals/material.json` | `examples/assets/metals/material.json` |
| `POST /assets/metals/material.json` | `examples/assets/metals/material.json` |

Keep the fixed write destination, validation, atomic replacement and
uncached GET. When migrating, copy any existing editor preset into the new
source location and check it into Git. Keep build output and personal
presets ignored. Update the server and browser tests to use the new route.

## Development and distribution

| | Development | Distribution |
| --- | --- | --- |
| Material | Shared source JSON | Packaged JSON beside the executable under `assets/` |
| Express | Runs while using the editor | Unnecessary |
| Native game | Reads the source file directly | Reads the packaged copy |
| After an edit | Restart the game to reload | Stage and distribute the updated asset |

After the proposed migration, launch the native game from `examples/`
during development. Jacket will find `assets/metals/material.json` there
before checking the packaged copy beside the executable.

```sh
cd examples
../.build/metals
```

On Windows, run `../.build/metals.exe` from the same directory.

To verify the workflow, save a distinctive color in the browser, stop
Express and launch the native game. The saved color should appear on the
first frame without recompiling. Then stage the assets and launch the
packaged game from its own directory to verify the distributed copy.

## Optional live reload

A later version could watch the source asset directory while the native
game runs. Watch for replacement of the JSON file as well as direct edits,
because Express saves by renaming a temporary file into place.

```text
Browser Save → Express writes JSON → Native watcher detects change
             → Jai deserializes and validates → GPU uniform updates
```

Keep the last valid material if a reload fails. Metals already updates
the Steel uniform when the material changes, so this workflow can reuse
the existing renderer without rebuilding its pipeline.

## Extending the pattern to a game

```text
game/
├── assets/
│   ├── materials/
│   │   ├── steel.json
│   │   └── wood.json
│   ├── levels/
│   │   └── level01.json
│   ├── entities/
│   │   └── player.json
│   └── lighting/
│       └── environment.json
├── editor/
│   ├── server.mjs
│   └── index.html
├── src/
│   ├── game.jai
│   └── editor.jai
└── modules/
    └── Game_Assets/
```

Put the data structures, validation and serialization in shared Jai modules.
Use Tweakpane for editing and Express for writing approved asset files.
Keep authored JSON under version control so a change to a material, level
or entity can be reviewed and shipped with the game.
