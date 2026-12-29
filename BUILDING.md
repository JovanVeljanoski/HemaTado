# Building HemaTado

Use an Apple silicon Mac running macOS 15 or later, with Apple Command Line Tools and Swift 6. The build runs from Terminal and doesn’t need the Xcode app.

```sh
git clone https://github.com/JovanVeljanoski/HemaTado.git
cd HemaTado
./build.sh
```

The first build downloads [Blood 0.0.26](https://github.com/anomalyco/blood) and [BigInt 5.7.0](https://github.com/attaswift/BigInt) into `.tools/` and checks both SHA-256 digests. It runs the Blood checks and tests, links the climate engine into the Swift app, then signs `HemaTado.app` locally. The app includes the Blood and BigInt license notices. Once built, it runs independently of the build directory.

## Try it without an account

```sh
HemaTado.app/Contents/MacOS/HemaTado --demo
```

Preview mode uses fictional rooms. Add `--render` to capture the app screens under `build/` and quit. The README screenshot comes from `build/window.png`.

## Tests

Run the app smoke test after building. It checks closing and reopening from the Dock, badge updates, chart switches, the power switch, heating indicator, pairing states and quitting during a pending adjustment. It uses synthetic data and sends no notifications.

```sh
bash Tests/quick-quit.sh
build/QuickQuit --demo
```

To test pairing and thermostat changes without touching a real home, install [uv](https://docs.astral.sh/uv/) and run the simulator on loopback. The pairing storage test needs the Mac’s Secure Enclave.

```sh
export UV_CACHE_DIR="$PWD/.tools/uv"
uv venv --python 3.11 .tools/sim
uv pip install --python .tools/sim/bin/python HAP-python==6.0.1
bash Tests/test.sh
bash Tests/run.sh
```

You can also pass a path to the [node-tado-client](https://github.com/mattdavis90/node-tado-client) fixture directory containing `zones.json`, `zone.states.json` and `zone.dayReport.json` to `Tests/run.sh`.

## Continuous integration

[macOS CI](https://github.com/JovanVeljanoski/HemaTado/actions/workflows/macos.yml) runs on Apple silicon with macOS 15 and 26 for pull requests and pushes to `master`. It builds the app, verifies its signature and architecture, tests the Blood engine, runs the loopback bridge simulator and exercises the app in demo mode.

On a virtual Mac, use `bash Tests/run.sh --in-memory` to skip the Secure Enclave storage test. The simulator still pairs, reads, changes the target and unpairs. Run the default test on a physical Mac before releasing to check encrypted storage as well.

## Where things live

- [engine/main.blood](engine/main.blood) handles setpoint changes, command routing, alert thresholds, chart scaling, caching and refresh intervals.
- [Sources](Sources) contains the AppKit window, chart, cloud client, local HomeKit client and pairing storage.
- The app stores the cloud session in Keychain with interactive prompts disabled. After rebuilding, use **Connect to tado°** if the old session is unavailable.
- Local pairing uses CryptoKit HPKE and the Secure Enclave. The encrypted file lives under `~/Library/Application Support/org.hematado.mac/Pairing` with user-only permissions. This does not isolate it from other software running as the same user. The local protocol implementation has not been independently audited.
- Daily reports are cached in `~/Library/Caches/org.hematado.mac/Reports`. Room metadata and alert thresholds live in app preferences.

Before upgrading from a version older than 0.2.3, unpair the bridge in the original app on your home Wi-Fi. Quit that app and pair again in the new version. The setup code can only start a new pairing.

Keep credentials, pairing records and real household data out of issues and commits.

[Device authorization](https://support.tado.com/en/articles/8565472-how-do-i-authenticate-to-access-the-rest-api) · [API limits](https://support.tado.com/en/articles/12165739-limitation-for-rest-api-usage) · [HomeKit bridge](https://support.tado.com/en/articles/3387324-how-do-i-set-up-tado-with-apple-homekit)
