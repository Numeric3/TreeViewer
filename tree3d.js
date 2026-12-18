/* Tree Viewer - a small hand written 3D renderer for the tree that Tree.au3 holds.
   No library and no network: the camera maths, the radial layout and the drawing are all here, so the page
   reads the same offline in a browser as it does inside the WebView2 view of Tree_viewer.au3. */
(function () {
  'use strict';

  var host = (window.chrome && window.chrome.webview) ? window.chrome.webview : null;

  var svg = document.getElementById('stage');
  var gGrid = document.getElementById('grid');
  var gEdges = document.getElementById('edges');
  var gNodes = document.getElementById('nodes');
  var NS = 'http://www.w3.org/2000/svg';

  var el = {
    inp: document.getElementById('inp'),
    name: document.getElementById('selName'),
    meta: document.getElementById('selMeta'),
    path: document.getElementById('selPath'),
    add: document.getElementById('btnAdd'),
    set: document.getElementById('btnSet'),
    del: document.getElementById('btnDel'),
    save: document.getElementById('btnSave'),
    load: document.getElementById('btnReload'),
    neu: document.getElementById('btnNew'),
    orbit: document.getElementById('tOrbit'),
    labels: document.getElementById('tLabels'),
    fitBtn: document.getElementById('btnFit'),
    panel: document.querySelector('.panel'),
    nodes: document.getElementById('statNodes'),
    depth: document.getElementById('statDepth'),
    leaves: document.getElementById('statLeaves'),
    note: document.getElementById('note'),
    toast: document.getElementById('toast')
  };

  /* ------------------------------------------------------------------ state */

  var items = {};            /* id -> what the host just sent */
  var views = {};            /* id -> the svg elements of that id, kept across renders */
  var ids = [];              /* host order, which is depth first */
  var grid = [];             /* one path per depth level */
  var selected = 0;
  var seen = 0;
  var tick = 0;
  var lastNote = '';
  var fitted = false;
  var errs = [];
  var consoleErrs = [];
  var stat = { saved: 0, file: '', ver: '' };

  var cam = { yaw: 0.55, pitch: 0.30, zoom: 1, focal: 1050, dist: 1150 };
  var view = { w: 800, h: 600, cx: 400, cy: 300 };
  /* The panel floats over the right of the stage, so the scene is moved left by fit() instead of being
     allowed to sit under it. */
  var shift = { x: 0 };
  var dragging = false, moved = 0, lastX = 0, lastY = 0, yawTo = null, held = false;

  var R0 = 96, RL = 132, LY = 150;
  var PAL = [
    ['#bff3ff', '#0c4a6e'], ['#d9c8ff', '#3b2a72'], ['#ffd0e6', '#6b1d46'],
    ['#ffe6ad', '#6b4a12'], ['#b6f5d2', '#12513a'], ['#ffb3b3', '#6b1f1f']
  ];

  /* ------------------------------------------------------------------ helpers */

  function mk(name, attrs, parent) {
    var n = document.createElementNS(NS, name);
    if (attrs) { for (var k in attrs) { n.setAttribute(k, attrs[k]); } }
    if (parent) { parent.appendChild(n); }
    return n;
  }

  function buildGradients() {
    var defs = svg.querySelector('defs');
    for (var i = 0; i < PAL.length; i++) {
      var g = mk('radialGradient', { id: 'sph' + i, cx: '34%', cy: '28%', r: '78%' }, defs);
      mk('stop', { offset: '0%', 'stop-color': '#ffffff', 'stop-opacity': '0.95' }, g);
      mk('stop', { offset: '34%', 'stop-color': PAL[i][0] }, g);
      mk('stop', { offset: '100%', 'stop-color': PAL[i][1] }, g);
    }
  }

  function measure() {
    view.w = svg.clientWidth || window.innerWidth;
    view.h = svg.clientHeight || window.innerHeight;
    view.cx = view.w / 2;
    view.cy = view.h / 2;
    svg.setAttribute('viewBox', '0 0 ' + view.w + ' ' + view.h);
  }

  function maxDepth() {
    var m = 0, i;
    for (i = 0; i < ids.length; i++) { if (items[ids[i]].depth > m) { m = items[ids[i]].depth; } }
    return m;
  }

  /* ------------------------------------------------------------------ layout */

  function countLeaves(n) {
    if (!n.kids.length) { n.leaves = 1; return 1; }
    var s = 0, i;
    for (i = 0; i < n.kids.length; i++) { s += countLeaves(items[n.kids[i]]); }
    n.leaves = s;
    return s;
  }

  /* A node sits on the circle of its level, in the middle of the arc its own leaves are owed. */
  function place(n, a0, a1, depth) {
    var r = depth === 0 ? 0 : R0 + depth * RL;
    var a = (a0 + a1) / 2;
    n.tx = r * Math.cos(a);
    n.tz = r * Math.sin(a);
    n.ty = depth * LY;
    n.ang = a;
    n.leafArc = n.kids.length ? (a1 - a0) : 0;
    var start = a0, span, kid, i;
    for (i = 0; i < n.kids.length; i++) {
      kid = items[n.kids[i]];
      span = n.leaves > 0 ? (a1 - a0) * (kid.leaves / n.leaves) : 0;
      place(kid, start, start + span, depth + 1);
      start += span;
    }
  }

  function layout() {
    if (!ids.length) { return; }
    countLeaves(items[ids[0]]);
    place(items[ids[0]], 0, Math.PI * 2, 0);
    var shift = (maxDepth() * LY) / 2, i;
    for (i = 0; i < ids.length; i++) { items[ids[i]].ty -= shift; }
  }

  /* A render replaces the records but keeps the numbers a node was drawn with, so a change animates from
     where the user saw it. A node that was not there before starts on top of its parent and grows in. */
  function absorb(rows) {
    var next = {}, order = [], i, r, old, fresh;
    for (i = 0; i < rows.length; i++) {
      r = rows[i];
      old = items[r.i];
      fresh = {
        id: r.i, parent: r.p, data: r.d, depth: r.dep, kids: [], leaves: 1,
        ang: 0, tx: 0, ty: 0, tz: 0, x: 0, y: 0, z: 0, appear: 0, flash: 0, v: null
      };
      if (old) {
        fresh.ang = old.ang;
        if (old.appear >= 1) { fresh.x = old.x; fresh.y = old.y; fresh.z = old.z; fresh.appear = 1; }
        if (String(old.data) !== String(fresh.data)) { fresh.flash = 1; }
      }
      next[r.i] = fresh;
      order.push(r.i);
    }
    for (i = 0; i < order.length; i++) {
      r = next[order[i]];
      if (r.parent !== -1 && next[r.parent]) { next[r.parent].kids.push(r.id); }
    }
    items = next;
    ids = order;
  }

  function seedPosition(n) {
    if (n.appear > 0) { return; }
    var p = n.parent !== -1 ? items[n.parent] : null;
    if (p && p.appear > 0) { n.x = p.x; n.y = p.y; n.z = p.z; }
    else { n.x = n.tx; n.y = n.ty; n.z = n.tz; }
  }

  /* ------------------------------------------------------------------ projection */

  function project(x, y, z) {
    var cy = Math.cos(cam.yaw), sy = Math.sin(cam.yaw);
    var cp = Math.cos(cam.pitch), sp = Math.sin(cam.pitch);
    var x1 = x * cy - z * sy;
    var z1 = x * sy + z * cy;
    var y2 = y * cp - z1 * sp;
    var z2 = y * sp + z1 * cp;
    var dz = cam.dist - z2;
    if (dz < 60) { dz = 60; }
    var s = (cam.focal / dz) * cam.zoom;
    return { x: view.cx + shift.x + x1 * s, y: view.cy + y2 * s, s: s, d: dz };
  }

  /* ------------------------------------------------------------------ drawing */

  function viewOf(n) {
    var v = views[n.id];
    if (!v) {
      v = { g: mk('g', { class: 'node' }, gNodes) };
      v.halo = mk('circle', { class: 'halo', filter: 'url(#soft)' }, v.g);
      v.body = mk('circle', { class: 'body' }, v.g);
      v.ring = mk('circle', { class: 'ring' }, v.g);
      v.text = mk('text', { class: 'label' }, v.g);
      v.g.addEventListener('click', function () { pick(n.id); });
      views[n.id] = v;
    }
    if (v.text.textContent !== String(n.data)) { v.text.textContent = String(n.data); }
    n.v = v;
    return v;
  }

  function edgeOf(n) {
    var v = views[n.id];
    if (!v) { viewOf(n); v = views[n.id]; }
    if (!v.edge && n.parent !== -1) { v.edge = mk('path', { class: 'edge' }, gEdges); }
    return v.edge;
  }

  function pruneViews() {
    var k;
    for (k in views) {
      if (!items[k]) {
        if (views[k].edge) { views[k].edge.remove(); }
        views[k].g.remove();
        delete views[k];
      }
    }
  }

  function ensureGrid(levels) {
    while (grid.length < levels) {
      grid.push(mk('path', { fill: 'none', stroke: '#7dd3fc', 'stroke-width': 1 }, gGrid));
    }
    while (grid.length > levels) { grid.pop().remove(); }
  }

  function drawGrid() {
    var max = maxDepth(), lvl, r, y, a, p, d = '';
    ensureGrid(max);
    var shift = (max * LY) / 2;
    for (lvl = 1; lvl <= max; lvl++) {
      r = R0 + lvl * RL;
      y = lvl * LY - shift;
      d = '';
      for (a = 0; a <= 40; a++) {
        p = project(r * Math.cos(a * Math.PI / 20), y, r * Math.sin(a * Math.PI / 20));
        d += (a ? 'L' : 'M') + p.x.toFixed(1) + ' ' + p.y.toFixed(1);
      }
      grid[lvl - 1].setAttribute('d', d + 'Z');
      grid[lvl - 1].setAttribute('stroke-opacity', Math.max(0.05, 0.26 - lvl * 0.03).toFixed(3));
    }
  }

  function relatedTo(id) {
    var set = {}, i, walk;
    if (!items[id]) { return set; }
    for (i = id; items[i]; i = items[i].parent) { set[i] = 1; }
    walk = function (j) {
      set[j] = 1;
      var k = items[j].kids, q;
      for (q = 0; q < k.length; q++) { walk(k[q]); }
    };
    walk(id);
    return set;
  }

  function radiusOf(n) { return 10 + 12 / (1 + n.depth * 0.35); }

  /* The panel is fixed over the right of the stage, so the part of the stage the scene may use is narrower
     than the window. Fit works out that box, the projected size of the tree, and the zoom between them. */
  function freeBox() {
    var pw = 0, r;
    if (el.panel) {
      r = el.panel.getBoundingClientRect();
      if (r.width > 0) { pw = view.w - r.left + 12; }
    }
    return { w: Math.max(160, view.w - pw), h: Math.max(160, view.h - 44) };
  }

  function extents() {
    var i, n, s, mx = 0, my = 0, r, cx = view.cx + shift.x;
    for (i = 0; i < ids.length; i++) {
      n = items[ids[i]];
      if (n.tx === undefined) { continue; }
      s = project(n.tx, n.ty, n.tz);
      r = radiusOf(n) * s.s + 40;                 /* the label under a node is part of its size */
      mx = Math.max(mx, Math.abs(s.x - cx) + r);
      my = Math.max(my, Math.abs(s.y - view.cy) + r);
    }
    return { x: mx, y: my };
  }

  function fit() {
    var e = extents(), free = freeBox(), k;
    if (e.x <= 0 || e.y <= 0) { return { zoom: cam.zoom, wide: 0, high: 0 }; }
    shift.x = (free.w - view.w) / 2;
    k = Math.min(free.w / (2 * e.x), free.h / (2 * e.y));
    cam.zoom = Math.max(0.2, Math.min(3.2, cam.zoom * k));
    e = extents();
    return { zoom: Math.round(cam.zoom * 1000) / 1000, shift: Math.round(shift.x), wide: Math.round(e.x * 2), high: Math.round(e.y * 2) };
  }

  function frame() {
    if (yawTo !== null) {
      var diff = yawTo - cam.yaw;
      while (diff > Math.PI) { diff -= Math.PI * 2; }
      while (diff < -Math.PI) { diff += Math.PI * 2; }
      cam.yaw += diff * 0.12;
      if (Math.abs(diff) < 0.004) { yawTo = null; }
    } else if (el.orbit.checked && !dragging && !held) {
      cam.yaw += 0.0024;
    }

    var i, n, s, v, rel = selected ? relatedTo(selected) : null;
    var pts = {};
    for (i = 0; i < ids.length; i++) {
      n = items[ids[i]];
      seedPosition(n);
      n.x += (n.tx - n.x) * 0.16;
      n.y += (n.ty - n.y) * 0.16;
      n.z += (n.tz - n.z) * 0.16;
      n.appear += (1 - n.appear) * 0.16;
      if (n.flash > 0) { n.flash -= 0.02; }
      pts[n.id] = project(n.x, n.y, n.z);
    }

    if (tick % 2 === 0) { drawGrid(); }
    tick++;

    var order = ids.slice().sort(function (a, b) { return pts[b].d - pts[a].d; });

    for (i = 0; i < order.length; i++) {
      n = items[order[i]];
      v = viewOf(n);
      s = pts[n.id];
      var r = radiusOf(n) * s.s * n.appear;
      /* Depth cueing that does not depend on how far the user has zoomed: dz over the camera distance is 1 in
         the middle of the scene, smaller in front and larger behind. The floor matters: at the zoom that fits a
         whole tree on screen, an absolute scale faded the back half out of readability. */
      var fade = Math.max(0.55, Math.min(1, 1.9 - 0.9 * (s.d / cam.dist))) * n.appear;
      if (rel && !rel[n.id]) { fade *= 0.2; }

      v.g.setAttribute('transform', 'translate(' + s.x.toFixed(1) + ' ' + s.y.toFixed(1) + ')');
      v.g.setAttribute('opacity', fade.toFixed(3));
      v.halo.setAttribute('r', (r * 1.85).toFixed(1));
      v.halo.setAttribute('fill', PAL[n.depth % PAL.length][0]);
      v.body.setAttribute('r', r.toFixed(1));
      v.body.setAttribute('fill', 'url(#sph' + (n.depth % PAL.length) + ')');
      if (n.flash > 0) { v.body.setAttribute('filter', 'url(#glow)'); }
      else { v.body.removeAttribute('filter'); }
      v.ring.setAttribute('r', (r + 5).toFixed(1));
      v.ring.setAttribute('stroke', n.flash > 0 ? '#fde68a' : '#ffffff');
      v.ring.setAttribute('opacity', n.id === selected ? 0.95 : (n.flash > 0 ? n.flash.toFixed(2) : 0));
      v.text.setAttribute('y', (r + 15).toFixed(1));
      v.text.setAttribute('font-size', (11 + 3 * Math.min(1.4, s.s)).toFixed(1));
      v.text.setAttribute('opacity', el.labels.checked ? fade.toFixed(3) : 0);

      if (n.parent !== -1 && items[n.parent]) {
        var pn = items[n.parent], ps = pts[pn.id], e = edgeOf(n);
        var m = project((pn.x + n.x) / 2 * 1.14, (pn.y + n.y) / 2, (pn.z + n.z) / 2 * 1.14);
        var qx = 2 * m.x - (ps.x + s.x) / 2, qy = 2 * m.y - (ps.y + s.y) / 2;
        var ef = Math.max(0.1, Math.min(0.8, ((ps.s + s.s) / 2 - 0.4) * 1.5)) * Math.min(pn.appear, n.appear);
        if (rel && !(rel[n.id] && rel[pn.id])) { ef *= 0.2; }
        e.setAttribute('d', 'M' + ps.x.toFixed(1) + ' ' + ps.y.toFixed(1) + 'Q' +
          qx.toFixed(1) + ' ' + qy.toFixed(1) + ' ' + s.x.toFixed(1) + ' ' + s.y.toFixed(1));
        e.setAttribute('stroke', PAL[n.depth % PAL.length][0]);
        e.setAttribute('stroke-opacity', ef.toFixed(3));
        e.setAttribute('stroke-width', (1.1 + 2.4 * s.s * n.appear).toFixed(2));
      }
    }

    pruneViews();
    requestAnimationFrame(frame);
  }

  /* ------------------------------------------------------------------ panel */

  function pathOf(id) {
    var out = [], i;
    for (i = id; items[i]; i = items[i].parent) { out.unshift(String(items[i].data)); }
    return out.join('  /  ');
  }

  function pick(id) {
    if (moved > 4) { return; }
    selected = id;
    syncPanel();
  }

  function syncPanel() {
    var n = items[selected], max = 0, leaves = 0, i;
    el.name.textContent = n ? String(n.data) : '(nothing selected)';
    el.meta.textContent = n
      ? 'id ' + n.id + ' - depth ' + n.depth + ' - ' + n.kids.length + ' child(ren) - ' + n.leaves + ' leaf(ves)'
      : 'click a node in the scene';
    el.path.textContent = n ? pathOf(n.id) : '';
    el.add.disabled = !n;
    el.set.disabled = !n;
    el.del.disabled = !n;
    el.inp.placeholder = n ? 'data for a child of "' + String(n.data) + '"' : 'no node selected';
    el.nodes.textContent = ids.length;
    for (i = 0; i < ids.length; i++) {
      if (items[ids[i]].depth > max) { max = items[ids[i]].depth; }
      if (!items[ids[i]].kids.length) { leaves++; }
    }
    el.depth.textContent = ids.length ? max + 1 : 0;
    el.leaves.textContent = leaves;
    el.note.textContent = (stat.saved ? 'saved in ' + stat.file : 'not saved - ' + stat.file + ' has the changes')
      + ' - WebView2 UDF ' + stat.ver;
    el.note.className = 'note ' + (stat.saved ? 'clean' : 'dirty');
  }

  function toast(msg, bad) {
    el.toast.textContent = msg;
    el.toast.className = 'show' + (bad ? ' bad' : '');
    clearTimeout(toast.t);
    toast.t = setTimeout(function () { el.toast.className = ''; }, 3200);
  }

  function field() { return el.inp.value; }

  var confirming = 0;
  el.del.addEventListener('click', function () {
    if (!selected) { return; }
    if (!confirming) {
      confirming = 1;
      el.del.textContent = 'Confirm delete';
      el.del.classList.add('confirm');
      setTimeout(function () {
        confirming = 0;
        el.del.textContent = 'Delete subtree';
        el.del.classList.remove('confirm');
      }, 3000);
      return;
    }
    confirming = 0;
    el.del.textContent = 'Delete subtree';
    el.del.classList.remove('confirm');
    TV.send('del', selected);
    el.inp.value = '';
  });

  el.add.addEventListener('click', function () { if (selected) { TV.send('add', selected, field()); } });
  el.set.addEventListener('click', function () { if (selected) { TV.send('set', selected, field()); } });
  el.save.addEventListener('click', function () { TV.send('save', 0); });
  el.load.addEventListener('click', function () { TV.send('load', 0); });
  el.neu.addEventListener('click', function () { TV.send('new', 0); });
  el.fitBtn.addEventListener('click', function () {
    var f = fit();
    toast('fitted: zoom ' + f.zoom + ', scene ' + f.wide + ' x ' + f.high + ' px');
  });

  el.inp.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') {
      if (e.shiftKey) { if (selected) { TV.send('add', selected, field()); } }
      else if (selected) { TV.send('set', selected, field()); }
    } else if (e.key === 'Escape') {
      el.inp.value = '';
    }
  });

  /* ------------------------------------------------------------------ orbit */

  svg.addEventListener('pointerdown', function (e) {
    dragging = true; moved = 0; lastX = e.clientX; lastY = e.clientY;
    svg.classList.add('dragging');
    svg.setPointerCapture(e.pointerId);
  });
  svg.addEventListener('pointermove', function (e) {
    if (!dragging) { return; }
    var dx = e.clientX - lastX, dy = e.clientY - lastY;
    lastX = e.clientX; lastY = e.clientY;
    moved += Math.abs(dx) + Math.abs(dy);
    cam.yaw += dx * 0.006;
    cam.pitch = Math.max(-1.15, Math.min(1.15, cam.pitch + dy * 0.005));
    yawTo = null;
  });
  function up() { dragging = false; svg.classList.remove('dragging'); }
  svg.addEventListener('pointerup', up);
  svg.addEventListener('pointercancel', up);
  svg.addEventListener('wheel', function (e) {
    e.preventDefault();
    cam.zoom = Math.max(0.35, Math.min(3.2, cam.zoom * (1 - e.deltaY * 0.0011)));
  }, { passive: false });
  svg.addEventListener('dblclick', function () {
    var n = items[selected];
    if (n && n.depth > 0) { yawTo = Math.PI / 2 - n.ang; }
  });
  window.addEventListener('resize', measure);

  /* ------------------------------------------------------------------ the API the host calls */

  var TV = {
    render: function (payload) {
      seen++;
      try {
        var rows = payload.nodes || [], wasSelected = selected;
        absorb(rows);
        layout();
        /* The first picture shows the whole tree; after that the zoom belongs to whoever is holding the mouse. */
        if (!fitted) { fitted = true; fit(); }
        stat.saved = payload.saved ? 1 : 0;
        stat.file = payload.file || '';
        stat.ver = payload.ver || '';
        if (!items[wasSelected]) { selected = rows.length ? rows[0].i : 0; }
        syncPanel();
        if (payload.note && payload.note !== lastNote) {
          lastNote = payload.note;
          toast(payload.note, /refused|failed|could not|not a valid/i.test(payload.note));
        }
      } catch (e) {
        errs.push('render: ' + e.message);
      }
    },

    /* op|arg|percent(data), the form the host splits on the pipe */
    send: function (op, id, data) {
      var msg = op + '|' + (id || 0) + '|' + encodeURIComponent(data === undefined ? '' : String(data));
      if (host) { host.postMessage(msg); }
      else { toast('no host, nothing to apply: ' + msg, true); }
      return msg;
    },

    save: function () { TV.send('save', 0); },

    /* Returned as objects, not strings: the host serialises whatever the script hands back, so a
       JSON.stringify here would arrive double escaped and unreadable. */
    stats: function () {
      var max = maxDepth();
      return {
        renders: seen, nodes: ids.length, depth: ids.length ? max + 1 : 0,
        selected: selected, saved: stat.saved, edges: countEdges()
      };
    },

    errors: function () { return errs.length; },
    consoleErrors: function () { return consoleErrs.length; },
    orbitOn: function () { return el.orbit.checked; },
    labelsOn: function () { return el.labels.checked; },
    selectedId: function () { return selected; },
    dataOf: function (id) { return items[id] ? String(items[id].data) : null; },
    ids: function () { return ids.join(','); },

    /* A held pose, for a screenshot that comes out the same twice: the slow drift stops where it is put. */
    pose: function (yaw, pitch, zoom) {
      cam.yaw = yaw; cam.pitch = pitch; cam.zoom = zoom;
      yawTo = null; held = true;
      return { yaw: cam.yaw, pitch: cam.pitch, zoom: cam.zoom };
    },

    fit: function () { return fit(); },

    /* the same click a finger makes, so the host can prove the scene is wired and not only painted */
    probeClick: function () {
      var n = items[ids.length > 1 ? ids[1] : ids[0]];
      if (!n || !views[n.id]) { return { clicked: -1, selected: selected }; }
      moved = 0;
      views[n.id].g.dispatchEvent(new MouseEvent('click', { bubbles: true }));
      return { clicked: n.id, selected: selected };
    }
  };

  function countEdges() {
    var c = 0, i;
    for (i = 0; i < ids.length; i++) { if (items[ids[i]].parent !== -1) { c++; } }
    return c;
  }

  window.addEventListener('error', function (e) { consoleErrs.push(String(e.message)); });

  window.TV = TV;

  /* ------------------------------------------------------------------ start */

  buildGradients();
  measure();
  requestAnimationFrame(frame);

  if (!host) {
    /* Opened in a plain browser, with no AutoIt on the other side. The demo tree is written out again here, in
       the same order as the table in Tree_viewer.au3, because a page opened from disk may not read that file.
       The names and parents are the same, so the picture is the one the app draws; only the editing needs the
       host, and the panel says so when it is asked to change something. */
    var demo = [
      ['United States', -1],
      ['West', 0], ['Midwest', 0], ['South', 0], ['Northeast', 0],
      ['California', 1], ['Washington', 1], ['Arizona', 1],
      ['Illinois', 2], ['Michigan', 2],
      ['Texas', 3], ['Georgia', 3],
      ['New York', 4], ['Massachusetts', 4], ['Pennsylvania', 4],
      ['Los Angeles County', 5], ['Santa Clara County', 5], ['King County', 6], ['Maricopa County', 7],
      ['Cook County', 8], ['Wayne County', 9],
      ['Harris County', 10], ['Travis County', 10], ['Fulton County', 11],
      ['New York County', 12], ['Erie County', 12], ['Suffolk County', 13], ['Philadelphia County', 14],
      ['Los Angeles', 15], ['San Jose', 16], ['Seattle', 17], ['Phoenix', 18],
      ['Chicago', 19], ['Detroit', 20],
      ['Houston', 21], ['Austin', 22], ['Atlanta', 23],
      ['Manhattan', 24], ['Buffalo', 25], ['Boston', 26], ['Philadelphia', 27]
    ];
    var rows = [], dep = [], q;
    for (q = 0; q < demo.length; q++) {
      dep[q] = demo[q][1] < 0 ? 0 : dep[demo[q][1]] + 1;
      rows.push({ i: q + 1, p: demo[q][1] < 0 ? -1 : demo[q][1] + 1, d: demo[q][0], dep: dep[q] });
    }
    TV.render({
      nodes: rows, file: 'none (no host)', saved: 0, ver: 'browser',
      note: 'opened without Tree_viewer.au3: the scene is live, but editing needs the AutoIt side'
    });
    selected = 1;
    syncPanel();
  }
})();
