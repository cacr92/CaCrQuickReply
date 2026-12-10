# Third-party notices

## CaCrQuickReply

- License: GPL-3.0 — see [LICENSE](LICENSE)
- The Capso-derived files below remain under the MIT license; their original
  notices are retained and are compatible with GPL-3.0.

## Capso — screenshot and annotation implementation

- Source: https://github.com/lzhgus/Capso
- Reference commit: `c78c73dedeb4d10c6dd166bf19d52df8a3b104ca`
- License: MIT — see [CAPSO-LICENSE.txt](CAPSO-LICENSE.txt)

Parts of the screenshot and annotation implementation were adapted from Capso
and are now maintained as project sources under
`Sources/QuickReply/Screenshot/Capture/` and
`Sources/QuickReply/Screenshot/Annotation/` (selection geometry, scrolling
capture and stitching, annotation object model and renderer). Adapted files
carry a one-line source note; behavior fixes and app integration live in the
surrounding CaCrQuickReply code.

`Sources/QuickReply/Screenshot/Capture/ScreenCaptureService.swift` is original
CaCrQuickReply code wrapping Apple's ScreenCaptureKit and is not derived from Capso.
Adapted files have been modified for platform/API updates, bug fixes and test
hooks, and remain under Capso's MIT terms.
