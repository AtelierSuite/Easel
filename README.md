# Easel

Drawing and painting app with layers, brushes, and Apple Pencil support, for iPhone, iPad, Mac, Windows and the web.

- `Easel`: the iPhone and iPad app.
- `EaselMac`: Easel for Mac, a native AppKit document app.
- `Shared`: the editor, panels and document handling both apps use.
- `Paintbrush`: the drawing engine (model, rendering, Photoshop and Pixelmator Pro files), a framework shared by the apps and their extensions.
- `Web`: Easel for the web, the offline web app at [easel.atelier.ktgk.app](https://easel.atelier.ktgk.app), with Paintbrush compiled to WebAssembly. See [Web/README.md](Web/README.md) and [Web/PLAN.md](Web/PLAN.md).
- `Windows`: the native WinUI editor using the shared drawing engine.

## Canvas size

A canvas can measure up to 30,000 pixels on either side and contain up to 67,108,864 pixels in total. For example, both 30,000 × 2,000 and 8,192 × 8,192 fit. A single full-size RGBA buffer uses up to 256 MiB. Layers, undo history and export can require additional memory.

## Actions on several layers

Start recording on a layer, make edits to it and other layers, then stop. Easel saves the action with the document. When you play it on another layer, Easel finds the other targets by their positions above or below the starting layer. For example, recording changes on one layer and the layer immediately above it lets you repeat those changes on another pair. Replaying on the original starting layer uses the original layer identities.

Batch playback works from the bottom up. It skips the original set, hidden or locked layers, and incomplete sets. Each destination layer participates at most once in that batch. Actions that need several existing layers are unavailable for flat PNG and JPEG file batches. An action can still create new layers when processing a flat file.

## Generative Fill and Generative Expand

These optional commands use a model you run with the [AUTOMATIC1111 API](https://github.com/AUTOMATIC1111/stable-diffusion-webui/wiki/API). Start WebUI with `--api` on port 7860, load an inpainting model and choose PNG output. Easel includes no model weights.

- On Windows and the web, select an area and choose Select → Generative Fill, or choose Image → Generative Expand. The server must run at `127.0.0.1`. For a browser, allow the exact Easel origin with `--cors-allow-origins`. Browser security settings may block local requests.
- On Mac, iPhone and iPad, use the selection controls for fill or enlarge the canvas in Canvas Size and choose Generative Expand. You can enter a trusted computer’s `.local` hostname if its server is already available on your private network.

Check the destination before generating. Easel sends the prompt, mask and a flattened image over unencrypted HTTP. Fill includes surrounding pixels for context. Expansion includes the whole visible canvas. Use only a server and network you trust. Cancelling discards the result in Easel, but the server may continue processing it.

The result appears on a separate layer with an editable mask. The longest generated edge is at most 1024 pixels before scaling back to the document. Undo removes the result and restores the previous canvas size.

## RAW layers

Open a DNG or add it as an image layer on Windows and web. On iOS and Mac, import a supported camera file from Files, Photos or a drop. Photos and other apps can supply a rendered copy instead of the camera original. Exposure and temperature controls are available when the layer retains its RAW source. Save an Easel copy to keep the original sensor data and adjustments.

Apple uses Core Image for supported cameras and can also develop portable RAW layers. The shared reader supports unsigned 8–16-bit and floating-point 16-, 24- and 32-bit DNGs with a 2×2 RGB Bayer mosaic or linear RGB samples in interleaved or separate planes. Floating-point development retains highlight values above white for exposure adjustments. The decoder limits padded sample counts to 48 million for floating-point files and 96 million for integer files. It requires a camera color matrix and reads strips or tiles with uncompressed, Deflate or supported lossless JPEG data. It applies linearization tables, repeating black levels, row and column corrections, and per-plane white levels. It handles a raw image inside a preview's SubIFD, active area, default crop and all eight orientations. Lossless JPEG support covers single interleaved scans with equal component sampling and row-aligned restart intervals. Lossy JPEG, proprietary camera formats and advanced calibration are outside the shared reader. Colors can differ from a camera preview or Core Image.

## Editable PDF text

PDF and PDF-compatible Illustrator copies can open with editable text layers. The reader supports simple fonts and horizontal Identity-H composite fonts with embedded Unicode mappings. For files without a Unicode mapping, it can read the Adobe Japan1, Korea1, CNS1 and GB1 collections. Font substitution can change letter widths. Vertical text, custom composite encodings and non-PDF Illustrator artwork are still unsupported.

The portable PDF writer keeps supported single-line Western text editable. Save an Easel copy to retain other scripts, custom fonts and complex styling.

The collection tables come from [Adobe’s PDF mapping resources](https://github.com/adobe-type-tools/mapping-resources-pdf). Run `python3 Scripts/pdf-collections.py` from the project root to regenerate them and the [distribution notice](Paintbrush/Adobe-PDF-Notice.txt) from the pinned revision.

## Photoshop color and precision

Easel keeps the source planes of supported 16-bit and 32-bit RGB and grayscale layers, 8-bit grayscale layers, and 8-bit and 16-bit CMYK layers. The editor shows an 8-bit RGB preview. On a supported pixel layer, open the color mode and bit depth menu in the layer controls to adjust exposure or an individual channel. In CMYK, a positive channel adjustment adds ink.

Save an Easel copy to keep the original samples and adjustable settings. Painting with the standard round brush or eraser aligns a transformed layer to the canvas and applies the current adjustments to the samples before blending the stroke. Undo restores the previous samples and settings. New empty layers inherit the bottom layer’s format.

PSD and PSB export keeps the source format for matching pixel layers with visibility, opacity, layer masks and full-opacity, unmasked pass-through groups. Supported blend modes include Normal, Multiply, Screen, Darken, Lighten, Difference, Exclusion, Overlay and Hard Light. Export bakes placement into the layer pixels at the source depth. Grid-aligned flips and quarter turns copy samples exactly. Fractional moves, rotation and scaling interpolate the pixels.

Imported high-depth pixel masks retain their samples through inversion and mask painting. Unchanged alpha and spot channels retain their original samples through renaming and Easel saves. New selections and edited extra channels use 8-bit coverage. Other brush tips, pixel operations, mixed formats, unsupported groups or blend modes, oversized transformed bounds, clipping, filters and effects can cause conversion to 8-bit RGB. Keep the original file for features outside this workflow. CMYK previews and brush conversion without a suitable color profile are approximate.
