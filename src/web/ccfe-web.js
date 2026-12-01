// ccfe-web: draw the screen ccfe describes, and send back the keys a person
// would press.  The program behind the page is the ordinary ccfe; nothing
// here decides what an action does.
(function () {
  'use strict';

  var $ = function (id) { return document.getElementById(id); };
  var screen = null;      // the last screen description
  var hello = {};         // who and where
  var term = null;        // the terminal pane, when xterm.js is there
  var wantConsole = false;

  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) { e.className = cls; }
    if (text !== undefined) { e.textContent = text; }
    return e;
  }

  function post(path, obj) {
    return fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-CCFE': '1' },
      body: JSON.stringify(obj || {})
    }).then(function (r) {
      if (r.status === 401) { location.reload(); }
      return r;
    });
  }
  // What the person has typed into the form on the screen and not yet sent,
  // by field position.  It goes with the next thing they do there.
  var edits = {};
  var focusAt = null;

  function send(obj) {
    if (screen && screen.screen === 'form' && !obj.form && !obj.raw && !obj.restart) {
      obj.form = { set: edits };
      if (focusAt !== null) { obj.form.focus = focusAt; }
    }
    edits = {};
    return post('/input', obj);
  }

  function bytes64(s) {
    var u = new TextEncoder().encode(s), b = '';
    for (var i = 0; i < u.length; i++) { b += String.fromCharCode(u[i]); }
    return btoa(b);
  }
  function from64(s) {
    var b = atob(s), u = new Uint8Array(b.length);
    for (var i = 0; i < b.length; i++) { u[i] = b.charCodeAt(i); }
    return u;
  }

  // ---- the terminal pane ----
  function makeTerm() {
    if (term || !window.Terminal) { return; }
    term = new window.Terminal({
      cols: hello.cols || 100,
      rows: hello.rows || 30,
      fontSize: 14,
      cursorBlink: true,
      theme: { background: '#10151b', foreground: '#d5dbe2' }
    });
    term.open($('term'));
    term.onData(function (d) { send({ raw: bytes64(d) }); });
  }

  function consoleShown() {
    return wantConsole || (screen && screen.screen === 'console');
  }

  function layout() {
    var con = consoleShown();
    $('console').hidden = !con;
    $('page').hidden = con;
    $('keys').hidden = con;
    $('noterm').hidden = !!window.Terminal;
    // The switch shows the view that is on.  While a program has the
    // terminal there is no page to go to, and the switch says so.
    var held = !!(screen && screen.screen === 'console');
    $('b-page').classList.toggle('on', !con);
    $('b-term').classList.toggle('on', con);
    $('b-page').setAttribute('aria-pressed', con ? 'false' : 'true');
    $('b-term').setAttribute('aria-pressed', con ? 'true' : 'false');
    $('b-page').disabled = held;
    $('termnote').hidden = !held;
    if (con && term) { term.focus(); }
  }

  // ---- the screens ----
  function keyBar(keys) {
    var f = $('keys');
    f.textContent = '';
    (keys || []).forEach(function (k) {
      var b = el('button');
      b.type = 'button';
      b.appendChild(el('b', '', k.key));
      b.appendChild(document.createTextNode(k.label));
      b.addEventListener('click', function () { send({ key: k.key }); });
      f.appendChild(b);
    });
  }

  function outLine(pre, src, text) {
    // An information line (the end marker) is centred for a console of a
    // fixed width; here the page centres it.
    if (src === 'C') { text = (text || '').replace(/^\s+|\s+$/g, ''); }
    pre.appendChild(el('span', src, text + '\n'));
  }

  function keyOf(fn) {
    var k = ((screen && screen.keys) || []).filter(function (x) { return x.fn === fn; })[0];
    return k ? k.key : null;
  }

  function drawForm(s, body) {
    var form = el('form', 'fields');
    form.addEventListener('submit', function (ev) {
      ev.preventDefault();
      send({ key: 'Enter' });
    });
    s.fields.forEach(function (f, i) {
      if (f.sep) {
        form.appendChild(el('div', 'sep', f.label));
        return;
      }
      var row = el('label', 'field' + (f.changed || edits[i] !== undefined ? ' changed' : ''));
      row.appendChild(el('span', 'name', (f.required ? '* ' : '') + f.label));
      var inp, val = edits[i] !== undefined ? edits[i] : (f.value || '');
      if (f.type === 'boolean') {
        inp = el('select');
        (f.nullable ? ['', 'YES', 'NO'] : ['YES', 'NO']).forEach(function (o) {
          var op = el('option', '', o);
          op.value = o;
          inp.appendChild(op);
        });
      } else {
        inp = el('input');
        inp.type = f.hidden ? 'password' : 'text';
        inp.autocomplete = 'off';
        inp.spellcheck = false;
        if (f.type === 'numeric' || f.type === 'integer') { inp.inputMode = 'decimal'; }
        if (f.type === 'ucstring') { inp.className = 'uc'; }
      }
      inp.value = val;
      inp.disabled = !f.enabled;
      inp.dataset.i = i;
      var changed = function () { edits[i] = inp.value; row.classList.add('changed'); };
      inp.addEventListener('input', changed);
      inp.addEventListener('change', changed);
      inp.addEventListener('focus', function () { focusAt = i; });
      row.appendChild(inp);
      if (f.list && f.type !== 'boolean' && f.enabled && keyOf('list')) {
        var lb = el('button', 'list', 'List');
        lb.type = 'button';
        lb.addEventListener('click', function () {
          focusAt = i;
          send({ key: keyOf('list') });
        });
        row.appendChild(lb);
      }
      form.appendChild(row);
    });
    var go = el('button', 'go', 'Enter=Do');
    go.type = 'submit';
    form.appendChild(go);
    body.appendChild(form);
    var at = focusAt !== null ? focusAt : s.cur;
    var target = form.querySelector('[data-i="' + at + '"]');
    if (target && !target.disabled) { target.focus(); }
  }

  function drawList(s, body) {
    var multi = s.type === 'multi-val';
    var ul = el('ul', 'menu list');
    s.items.forEach(function (it, i) {
      var li = el('li', i === s.cur ? 'sel' : '');
      var text = it.name + (it.descr ? '   ' + it.descr : '');
      if (multi) {
        var lab = el('label', 'pick');
        var cb = el('input');
        cb.type = 'checkbox';
        cb.checked = !!it.on;
        cb.dataset.i = i;
        lab.appendChild(cb);
        lab.appendChild(document.createTextNode(' ' + text));
        li.appendChild(lab);
      } else if (s.type === 'display') {
        li.appendChild(el('span', 'line', text));
      } else {
        var b = el('button', '', text);
        b.type = 'button';
        b.addEventListener('click', function () { send({ select: i }); });
        li.appendChild(b);
      }
      ul.appendChild(li);
    });
    body.appendChild(ul);
    if (multi) {
      var ok = el('button', 'go', 'Enter=Do');
      ok.type = 'button';
      ok.addEventListener('click', function () {
        var picks = [];
        ul.querySelectorAll('input:checked').forEach(function (c) { picks.push(+c.dataset.i); });
        send({ pick: picks });
      });
      body.appendChild(ok);
    }
  }

  function drawPrompt(s, body) {
    var form = el('form', 'fields');
    var row = el('label', 'field');
    row.appendChild(el('span', 'name', s.prompt || ''));
    var inp = el('input');
    inp.type = 'text';
    inp.autocomplete = 'off';
    inp.value = s.value || '';
    row.appendChild(inp);
    form.appendChild(row);
    var go = el('button', 'go', 'Enter=Do');
    go.type = 'submit';
    form.appendChild(go);
    form.addEventListener('submit', function (ev) {
      ev.preventDefault();
      send({ answer: inp.value });
    });
    body.appendChild(form);
    inp.focus();
  }

  function draw() {
    var s = screen || {};
    if (s.screen !== 'form') { edits = {}; focusAt = null; }
    var body = $('body');
    $('modal').hidden = true;
    $('where').textContent =
      (hello.user || '') + '@' + (hello.host || '') + '  ' + (s.instance || hello.instance || '');
    document.title = (s.title || 'CCFE') + ' - ' + (hello.host || '');
    layout();

    if (s.screen === 'message') {
      // Drawn over the screen that raised it, which stays as it was.
      $('m-title').textContent = s.title || '';
      $('m-text').textContent = s.text || '';
      $('m-ok').textContent = s.hint || 'OK';
      $('modal').hidden = false;
      $('m-ok').focus();
      return;
    }

    $('title').textContent = s.title || '';
    $('top').textContent = (s.top || []).join('\n');
    body.textContent = '';
    keyBar(s.keys);

    if (s.screen === 'menu') {
      var ul = el('ul', 'menu');
      s.items.forEach(function (it, i) {
        var li = el('li', (i === s.sel ? 'sel ' : '') + (it.verb ? '' : 'noact'));
        var b = el('button', '', it.descr);
        b.type = 'button';
        b.addEventListener('click', function () { send({ select: i }); });
        li.appendChild(b);
        ul.appendChild(li);
      });
      body.appendChild(ul);
    } else if (s.screen === 'form') {
      drawForm(s, body);
    } else if (s.screen === 'list') {
      drawList(s, body);
    } else if (s.screen === 'prompt') {
      drawPrompt(s, body);
    } else if (s.screen === 'running' || s.screen === 'output') {
      var st = 'Status: ' + (s.status || '');
      if (s.screen === 'output') {
        st += '  [ES=' + s.es + ']   stdout: ' + s.stdout + '   stderr: ' + s.stderr +
          '   ' + s.time + (s.filtered ? '   (' + s.view + ')' : '');
      }
      body.appendChild(el('div', 'status', st));
      var pre = el('pre', 'out');
      pre.id = 'out';
      (s.lines || []).forEach(function (l) { outLine(pre, l[0], l[1] === undefined ? '' : l[1]); });
      body.appendChild(pre);
    } else if (s.screen === 'ended') {
      var d = el('div', 'ended');
      d.appendChild(el('p', '', 'The session has ended' +
        (s.signal ? ' (signal ' + s.signal + ').' : ' (exit status ' + s.exit + ').')));
      var again = el('button', '', 'Start again');
      again.type = 'button';
      again.addEventListener('click', function () { send({ restart: true }); });
      d.appendChild(again);
      body.appendChild(d);
    }
  }

  // ---- keys typed on the page (the terminal pane takes its own) ----
  var NAMED = {
    ArrowUp: 'Up', ArrowDown: 'Down', ArrowLeft: 'Left', ArrowRight: 'Right',
    Home: 'Home', End: 'End', PageUp: 'PageUp', PageDown: 'PageDown',
    Enter: 'Enter', Tab: 'Tab', Backspace: 'Backspace', Delete: 'Delete'
  };
  document.addEventListener('keydown', function (ev) {
    if (consoleShown() || !screen || screen.screen === 'ended') { return; }
    var typing = ev.target && /^(INPUT|TEXTAREA|SELECT)$/.test(ev.target.tagName);
    var k = null;
    if (/^F([1-9]|1[0-2])$/.test(ev.key)) { k = ev.key; }
    else if (typing) { return; }   // the field takes everything but function keys
    else if (NAMED[ev.key]) { k = NAMED[ev.key]; }
    else if (ev.ctrlKey && /^[a-z]$/i.test(ev.key)) { k = '^' + ev.key.toUpperCase(); }
    else if (ev.altKey && ev.key.length === 1) { k = 'M-' + ev.key; }
    else if (!ev.ctrlKey && !ev.metaKey && ev.key.length === 1) { k = ev.key; }
    if (!k) { return; }
    if (ev.ctrlKey && /^\^[RTNW]$/.test(k)) { return; }   // the browser's own
    ev.preventDefault();
    send({ key: k });
  });

  $('m-ok').addEventListener('click', function () { send({ key: 'Enter' }); });
  $('b-page').addEventListener('click', function () {
    wantConsole = false;
    layout();
  });
  $('b-term').addEventListener('click', function () {
    wantConsole = true;
    layout();
  });
  $('b-pair').addEventListener('click', function () {
    post('/pair').then(function (r) { return r.json(); }).then(function (j) {
      $('m-title').textContent = 'Key for an assistant';
      $('m-text').textContent =
        'Give this key to the assistant that will work beside you. ' +
        'It sees this screen and can press the same keys.\n\n' + j.key +
        '\n\nMCP address: ' + location.origin + '/mcp  (Authorization: Bearer KEY)';
      $('m-ok').textContent = 'OK';
      $('modal').hidden = false;
      var once = function () {
        $('m-ok').removeEventListener('click', once, true);
        $('modal').hidden = true;
      };
      $('m-ok').addEventListener('click', function (ev) {
        ev.stopImmediatePropagation();
        once();
      }, { capture: true, once: true });
    });
  });

  // ---- the stream from the server ----
  var es = new EventSource('/events');
  es.addEventListener('hello', function (e) {
    hello = JSON.parse(e.data);
    makeTerm();
  });
  es.addEventListener('reset', function () { if (term) { term.reset(); } });
  es.addEventListener('size', function (e) {
    var z = JSON.parse(e.data);
    if (term) { term.resize(z.cols, z.rows); }
  });
  es.addEventListener('term', function (e) { if (term) { term.write(from64(e.data)); } });
  es.addEventListener('screen', function (e) {
    screen = JSON.parse(e.data);
    draw();
  });
  es.addEventListener('line', function (e) {
    var l = JSON.parse(e.data), pre = $('out');
    if (screen && screen.screen === 'running') {
      (screen.lines = screen.lines || []).push([l.src, l.text]);
    }
    if (pre) {
      outLine(pre, l.src, l.text);
      window.scrollTo(0, document.body.scrollHeight);
    }
  });
  es.onerror = function () {
    $('where').textContent = 'Connection lost. Reload the page.';
  };
})();
