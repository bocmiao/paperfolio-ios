# Real-photo scan benchmark

The `chinese` and `holdout` collections compare balanced monochrome and
colour PDFs against TestFlight 3. The identifiers starting with `cn` keep the
whole frame; `cnTurn` inputs are rotated a quarter turn counterclockwise
before both engines run. Geometry-only and combined outputs are separate
from those two PDFs. In compact mode match the recorded SHA-256 to the
baseline crop before comparing. The full reference stores the crop itself.

The first two sheets of holdout.tsv are additional shadow/crease development
photos. Reserve the other six sheets until tuning is complete. The first
collection also includes six earlier regression examples. Different
photographs can show the same printed content. These are engineering checks,
not a claim of general recognition accuracy.

New source photographs are referenced by URL and SHA-256 only. They come from
[Doc-Image-Tool](https://github.com/jiangnanboy/Doc-Image-Tool),
[Dewarp](https://github.com/syOpt/Dewarp),
[SimdGcdrNet](https://github.com/sdcb/SimdGcdrNet), and the shadow examples
credited below. The Dewarp repository does not specify a redistribution
license. Keep photo comparisons internal and out of app resources.

The manual Measure scan quality workflow processes the checksummed public photos in photos.tsv with the Apple frameworks. Select the reference input for the TestFlight build 2 engine, or leave it off for the selected revision. Artifacts are encrypted for the repository's configured delivery recipient.

For a local run on macOS use `swift run -c release --package-path scripts/scan-benchmark ScanBenchmark /path/to/photos /path/to/results`. Name each JPEG after its manifest ID. The four shade inputs fill the frame and are only scored for image treatment. The other nine go through automatic edge selection. All receive the same Standard capture setting and the same quality presets, with OCR disabled.

## Source credits

- page — [Felix Hertlein, Inv3DReal](https://github.com/FelixHertlein/inv3d-model/tree/bca21b57e0b36e788ba462218d5ca54b4cbdaf9c/input/inv3d_real/data), photographs of printed fictitious invoices, project under MIT.
- shade — [小天在线学理工, waterfilling-document-shadow-removal](https://github.com/googleismylove/waterfilling-document-shadow-removal/tree/0254315a641ce76e0ee918bb4d200c88f1359ab4/examples), project under MIT.
- book — [Samm Du, pyimgscan](https://github.com/sammdu/pyimgscan/tree/63cd2ca60bb650eec9fb7f62307111f84cf6d1af/test), project under MIT.
- table — [Rouizi, learn-opencv-by-building-a-document-scanner](https://github.com/Rouizi/learn-opencv-by-building-a-document-scanner/tree/dc9985bdfe600adcb1f267c03db1e5e7926aedfc/input), project under MIT.
- invoice_02 — [Taipei 101 Mall uniform invoice QP43645474, Solomon203](https://commons.wikimedia.org/wiki/File:Taipei_101_Mall_uniform_invoice_QP43645474.jpg), [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). Cropped, enhanced and recompressed derivatives retain the same license.

Photos are retrieved only by this benchmark. The app bundle does not include them.
