# Contributing to Stillline

For a compatibility issue, open a report in
[Issues](https://github.com/nobottomline/Stillline/issues) with the package
version and what the receiving device observed. Never attach call recordings,
meeting links, account details, device identifiers or unfiltered logs.

For a code change, use a topic branch and describe the behavior before and
after the change. Follow the [build and test instructions](README.md#building-and-testing).
Include a synthetic regression test for capture or timing changes. Use a
disposable iOS simulator for controls. State which hardware, if any, you tested.

- Keep manual silence independent from every preset. No voice-triggered unmute.
- Keep capture callbacks bounded. Never save or transmit media for diagnostics.
- Never inject into unselected or system apps. Keep the filter allowlist strict.
- Keep the bar small. Prefer a clear state on an existing control to another row.
- Do not commit packages, SDKs or build products.
- If you used AI on a pull request, check the AI disclosure box and list the model and harness.

Pull requests run local-media, helper, and simulator checks on macOS. Packaging
(`Tests/build.sh`) also needs Theos, the two iPhoneOS SDKs, `gmake` and
`dpkg`. Run it locally before proposing a release.
