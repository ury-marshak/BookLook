import Foundation

/// Trusted renderer shell with no reading-order or navigation state. Swift supplies
/// only the next adjacent chapter/part needed to cover the crop.
enum EPUBThumbnailSliceShell {
    static let html = Data(#"""
    <!doctype html><meta charset="utf-8">
    <style>
      html, body { margin: 0; overflow: hidden; background: Canvas; }
      main { position: relative; height: 100vh; overflow: clip; }
      iframe { position: absolute; display: block; width: 100%; border: 0; overflow: hidden; }
    </style>
    <main></main>
    <script>
    (() => {
      'use strict';
      \#(EPUBReaderShell.chapterThemeJS)
      const book = document.querySelector('main');
      const frames = [];
      const pause = () => new Promise(resolve => setTimeout(resolve, 20));
      const measured = child => Math.max(72, Math.ceil(child.body.getBoundingClientRect().height), child.body.scrollHeight);
      window.slice = {
        reset(dark) {
          book.replaceChildren();
          frames.length = 0;
          document.documentElement.style.colorScheme = dark ? 'dark' : 'light';
        },
        async add(url, zoom, dark, prepend) {
          const frame = document.createElement('iframe');
          frame.setAttribute('sandbox', 'allow-same-origin');
          frame.setAttribute('scrolling', 'no');
          frame.style.top = `${innerHeight}px`;
          frame.style.height = '1px';
          const load = new Promise(resolve => {
            frame.addEventListener('load', () => resolve(true), {once:true});
            frame.addEventListener('error', () => resolve(false), {once:true});
          });
          frame.src = url;
          book.append(frame);
          if (!await load) return null;
          const child = frame.contentDocument;
          if (!child?.body || child.URL !== url || child.querySelector('meta[name="booklook-unreadable"], meta[name="booklook-evicted"]')) return null;
          const style = child.createElement('style');
          style.textContent = chapterTheme(zoom, dark);
          child.head.append(style);
          // Force style/layout before querying FontFaceSet readiness.
          let height = measured(child);
          await child.fonts?.ready;
          for (let attempt = 0; attempt < 3; ++attempt) {
            height = measured(child);
            if (!Number.isFinite(height) || height > 200000) return null;
            frame.style.height = `${height}px`;
          }
          if (prepend) frames.unshift({frame, child, height});
          else frames.push({frame, child, height});
          return height;
        },
        async place(offset) {
          let top = -offset;
          for (const {frame, height} of frames) {
            frame.style.top = `${top}px`;
            top += height;
          }
          // Await decode only for visible images of a bounded size, as in the
          // reader. Swift also imposes a deadline on the whole operation.
          for (const {frame, child} of frames) {
            const top = frame.getBoundingClientRect().top;
            for (const image of child.images) {
              const rect = image.getBoundingClientRect();
              if (rect.bottom + top <= 0 || rect.top + top >= innerHeight || rect.right <= 0 || rect.left >= innerWidth) continue;
              if (!image.complete) await Promise.race([
                new Promise(resolve => { image.addEventListener('load', resolve, {once:true}); image.addEventListener('error', resolve, {once:true}); }),
                new Promise(resolve => setTimeout(resolve, 250)),
              ]);
              const bytes = image.naturalWidth * image.naturalHeight * 4;
              if (bytes && bytes <= 8 * 1024 * 1024) await image.decode().catch(() => {});
            }
          }
          await pause();
          return [innerWidth, innerHeight];
        },
      };
    })();
    </script>
    """#.utf8)
}
