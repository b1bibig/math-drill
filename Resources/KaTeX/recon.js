'use strict';
// Photo recon renderer. Fragments come from the OCR model (untrusted), so they are parsed inert in a
// <template>, filtered against the same allow-lists as ReconSanitizer.swift, and only then attached.
(function () {
  const ALLOWED_TAGS = new Set([
    'div', 'span', 'p', 'br', 'b', 'i', 'u', 'strong', 'em', 'sup', 'sub', 'small',
    'table', 'thead', 'tbody', 'tr', 'td', 'th', 'colgroup', 'col', 'ol', 'ul', 'li', 'hr', 'img',
    'svg', 'g', 'path', 'line', 'polyline', 'polygon', 'rect', 'circle', 'ellipse', 'text', 'tspan',
    'defs', 'marker'
  ]);
  const DROPPED_WITH_CONTENT = new Set([
    'script', 'style', 'iframe', 'object', 'embed', 'foreignobject', 'template', 'noscript', 'textarea',
    'title', 'head', 'select', 'button', 'form', 'math', 'video', 'audio', 'canvas', 'applet', 'frame',
    'frameset', 'xmp', 'plaintext', 'noembed', 'noframes', 'a', 'link', 'meta', 'base', 'image', 'use',
    'animate', 'set', 'animatetransform', 'animatemotion', 'filter', 'pattern', 'mask', 'clippath'
  ]);
  const ALLOWED_ATTRS = new Set([
    'class', 'style', 'colspan', 'rowspan', 'alt', 'data-desc', 'src', 'id',
    'viewbox', 'width', 'height', 'x', 'y', 'x1', 'y1', 'x2', 'y2', 'cx', 'cy', 'r', 'rx', 'ry', 'dx', 'dy',
    'd', 'points', 'fill', 'stroke', 'stroke-width', 'stroke-dasharray', 'stroke-linecap', 'stroke-linejoin',
    'fill-opacity', 'stroke-opacity', 'opacity', 'font-size', 'font-family', 'font-style', 'font-weight',
    'text-anchor', 'dominant-baseline', 'transform', 'marker-start', 'marker-mid', 'marker-end',
    'refx', 'refy', 'markerwidth', 'markerheight', 'markerunits', 'orient', 'xmlns', 'preserveaspectratio'
  ]);
  const IMAGE_SRC = /^data:image\/(png|jpeg|jpg|webp|gif);base64,[A-Za-z0-9+/=\s]+$/i;
  const LOCAL_URL_REF = /^url\(#[A-Za-z0-9_-]+\)$/;

  function attributeAllowed(tag, name, value) {
    if (name.startsWith('on') || !ALLOWED_ATTRS.has(name)) { return false; }
    const compact = value.toLowerCase().replace(/\s+/g, '');
    if (compact.includes('javascript:') || compact.includes('vbscript:') || compact.includes('expression(') ||
        compact.includes('@import') || compact.includes('behavior:')) { return false; }
    if (name === 'src') { return tag === 'img' && IMAGE_SRC.test(value.trim()); }
    if (compact.includes('url(')) { return name !== 'style' && LOCAL_URL_REF.test(compact); }
    return true;
  }

  function clean(node) {
    for (const child of Array.from(node.childNodes)) {
      if (child.nodeType === Node.TEXT_NODE) { continue; }
      if (child.nodeType !== Node.ELEMENT_NODE) { child.remove(); continue; }
      const tag = child.localName.toLowerCase();
      if (DROPPED_WITH_CONTENT.has(tag)) { child.remove(); continue; }
      if (!ALLOWED_TAGS.has(tag)) {
        clean(child);
        child.replaceWith(...Array.from(child.childNodes));
        continue;
      }
      for (const attr of Array.from(child.attributes)) {
        if (!attributeAllowed(tag, attr.name.toLowerCase(), attr.value)) { child.removeAttribute(attr.name); }
      }
      if (tag === 'img' && !child.hasAttribute('src')) { child.remove(); continue; }
      clean(child);
    }
  }

  // DOMParser documents have scripting disabled and never load resources, so nothing in the
  // fragment is even evaluated until it has been cleaned and imported.
  function sanitizedFragment(html) {
    const parsed = new DOMParser().parseFromString('<!DOCTYPE html><body>' + String(html || ''), 'text/html');
    clean(parsed.body);
    const fragment = document.createDocumentFragment();
    for (const node of Array.from(parsed.body.childNodes)) {
      fragment.appendChild(document.importNode(node, true));
    }
    return fragment;
  }

  function nextFrame() { return new Promise((resolve) => requestAnimationFrame(() => resolve())); }

  function withTimeout(promise, ms) {
    return Promise.race([promise, new Promise((resolve) => setTimeout(resolve, ms))]);
  }

  function renderMath(element) {
    if (typeof renderMathInElement !== 'function') { return; }
    renderMathInElement(element, {
      delimiters: [
        { left: '$$', right: '$$', display: true },
        { left: '\\[', right: '\\]', display: true },
        { left: '\\(', right: '\\)', display: false },
        { left: '$', right: '$', display: false }
      ],
      // KaTeX spans inside <svg><text> would break the SVG.
      ignoredTags: ['script', 'noscript', 'style', 'textarea', 'pre', 'code', 'option', 'svg'],
      throwOnError: false,
      strict: 'ignore',
      output: 'html'
    });
  }

  function applyPreviewScale() {
    const root = document.getElementById('root');
    if (!root || !document.documentElement.classList.contains('preview')) { return; }
    const scale = Math.min(1.6, Math.max(0.3, (window.innerWidth - 8) / 619));
    root.style.zoom = String(scale);
  }

  window.addEventListener('resize', applyPreviewScale);

  document.addEventListener('click', (event) => {
    const target = event.target instanceof Element ? event.target.closest('.fig-missing') : null;
    if (!target) { return; }
    const page = target.closest('.recon-page');
    if (!page) { return; }
    const pageIndex = Number(page.dataset.index || 0);
    const slot = Array.from(page.querySelectorAll('.fig-missing')).indexOf(target);
    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.figTap;
    if (handler && slot >= 0) { handler.postMessage({ page: pageIndex, slot: slot }); }
  });

  // Swift awaits this through callAsyncJavaScript; it resolves only after math, fonts, images and two frames.
  window.renderRecon = async function (pages, mode) {
    const root = document.getElementById('root');
    document.documentElement.classList.toggle('preview', mode === 'preview');
    root.textContent = '';
    (pages || []).forEach((html, index) => {
      const section = document.createElement('section');
      section.className = 'recon-page';
      section.dataset.index = String(index);
      section.appendChild(sanitizedFragment(html));
      root.appendChild(section);
    });
    renderMath(root);
    applyPreviewScale();

    if (document.fonts && document.fonts.ready) { await withTimeout(document.fonts.ready, 5000); }
    const images = Array.from(root.querySelectorAll('img'));
    await withTimeout(Promise.all(images.map((img) => (img.decode ? img.decode() : Promise.resolve()).catch(() => {}))), 5000);
    await nextFrame();
    await nextFrame();

    const text = root.textContent || '';
    return {
      pages: root.children.length,
      unknownMarks: text.split('[?]').length - 1,
      figureSlots: root.querySelectorAll('.fig-missing').length,
      height: Math.ceil(document.documentElement.scrollHeight)
    };
  };
})();
