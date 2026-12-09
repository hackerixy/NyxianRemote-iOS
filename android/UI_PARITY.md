Android home-screen parity implementation notes

The Android home screen now follows the iOS hierarchy: NYXIAN header, Remote Play hero, console card with primary actions, side-by-side connection mode tiles, and the same lower feature sections. Android-specific pairing, discovery, stream, and controller actions remain native.


Additional refinement: connection mode is persisted, the console artwork and gradient card are custom Android views/drawables, Quick Access tiles now use the same two-card composition as iOS, and manual console save/pairing no longer depends on a removed IP input field.

Compile fix: Settings quick access now targets the retained stream-settings card field, avoiding a local-scope reference.
