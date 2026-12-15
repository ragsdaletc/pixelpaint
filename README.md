# PixelPaint

Native iPad app for painting hard-pixel PBR textures onto 3D models.
See [docs/SPEC.md](docs/SPEC.md) for the full feature list and plan.

## Building

There is no Mac involved. Every push to `main` builds the app on a GitHub
Actions macOS runner (`.github/workflows/build.yml`):

1. XcodeGen turns `project.yml` into an Xcode project.
2. `xcodebuild` compiles an unsigned app.
3. The app is zipped into `PixelPaint.ipa` and attached to the run as an artifact.

## Installing on the iPad (Windows)

1. Open the repo's **Actions** tab, pick the latest green run, and download
   the **PixelPaint-ipa** artifact. Unzip it to get `PixelPaint.ipa`.
2. Connect the iPad by USB and open Sideloadly.
3. Drag `PixelPaint.ipa` into Sideloadly, enter your Apple ID, press Start.
4. First install only: on the iPad, go to Settings → General →
   VPN & Device Management, and trust your Apple ID.
5. Also first time only: Settings → Privacy & Security → Developer Mode → on
   (the iPad restarts).

With a free Apple ID the app stops opening after 7 days. Re-run step 3 to
refresh it. A paid developer account extends this to a year.
