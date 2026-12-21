# Easel

Drawing and painting app with layers, brushes, and Apple Pencil support, for iPhone, iPad, Mac and the web.

- `Easel`: the iPhone and iPad app.
- `EaselMac`: Easel for Mac, a native AppKit document app.
- `Shared`: the editor, panels and document handling both apps use.
- `Paintbrush`: the drawing engine (model, rendering, Photoshop and Pixelmator Pro files), a framework shared by the apps and their extensions.
- `Web`: Easel for the web, the offline web app at [easel.atelier.ktgk.app](https://easel.atelier.ktgk.app), with Paintbrush compiled to WebAssembly. See [Web/README.md](Web/README.md) and [Web/PLAN.md](Web/PLAN.md).

## Generative Fill and Generative Expand

These optional commands use a model you run with the [AUTOMATIC1111 API](https://github.com/AUTOMATIC1111/stable-diffusion-webui/wiki/API). Start WebUI with `--api` on port 7860, load an inpainting model and choose PNG output. Easel includes no model weights.

- On Windows and the web, select an area and choose Select → Generative Fill, or choose Image → Generative Expand. The server must run at `127.0.0.1`. For a browser, allow the exact Easel origin with `--cors-allow-origins`. Browser security settings may block local requests.
- On Mac, iPhone and iPad, use the selection controls for fill or enlarge the canvas in Canvas Size and choose Generative Expand. You can enter a trusted computer’s `.local` hostname if its server is already available on your private network.

Check the destination before generating. Easel sends the prompt, mask and a flattened image over unencrypted HTTP. Fill includes surrounding pixels for context. Expansion includes the whole visible canvas. Use only a server and network you trust. Cancelling discards the result in Easel, but the server may continue processing it.

The result appears on a separate layer with an editable mask. The longest generated edge is at most 1024 pixels before scaling back to the document. Undo removes the result and restores the previous canvas size.
