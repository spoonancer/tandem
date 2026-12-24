'use strict';
// The page is a descent. One frame loop drives the sky, the headlines, the scene and the travelling bar.
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
const mix = (a, b, t) => a + (b - a) * t;
const part = (p, a, b) => clamp((p - a) / (b - a));
const ease = t => t * t * (3 - 2 * t);
const calm = matchMedia('(prefers-reduced-motion: reduce)');

/** A spring you can retarget at any moment without a jump. */
class Spring {
  constructor(x, stiffness = 150, damping = 20) { this.x = this.to = x; this.v = 0; this.k = stiffness; this.c = damping; }
  step(dt) {
    if (calm.matches) { this.x = this.to; this.v = 0; return this.x; }
    for (let left = dt; left > 0; left -= 1 / 120) { const h = Math.min(left, 1 / 120); this.v += ((this.to - this.x) * this.k - this.v * this.c) * h; this.x += this.v * h; }
    return this.x;
  }
}

// ---------- sky ----------
const skies = [ // top, bottom, how much cloud
  ['#0a1f96', '#2f74ff', .98], ['#0d2cb4', '#3a86ff', .60], ['#1232bd', '#4c8dff', .72],
  ['#8cc6ff', '#dcecff', .62], ['#a5ccff', '#e6e9ff', .62], ['#b9cdff', '#f1e6ff', .95],
].map(([a, b, c]) => [...hex(a), ...hex(b), c]);
function hex(s) { return [1, 3, 5].map(i => parseInt(s.slice(i, i + 2), 16) / 255); }

const sky = (() => {
  const canvas = $('#sky'), gl = canvas.getContext('webgl', { antialias: false, powerPreference: 'low-power' });
  if (!gl) { canvas.remove(); return null; }
  const vert = 'attribute vec2 a;void main(){gl_Position=vec4(a,0.,1.);}';
  const frag = `precision highp float;
uniform vec2 size; uniform float time, fall, rush, cover, voice; uniform vec3 top, low; uniform vec2 lamp;
float hash(vec2 p){ p=fract(p*vec2(123.34,456.21)); p+=dot(p,p+45.32); return fract(p.x*p.y); }
float noise(vec2 p){ vec2 i=floor(p), f=fract(p); f=f*f*f*(f*(f*6.-15.)+10.);
  return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),f.x),f.y); }
float fbm(vec2 p){ float s=0.,a=.5; for(int i=0;i<5;i++){ s+=a*noise(p); p=mat2(1.6,1.2,-1.2,1.6)*p+7.3; a*=.5; } return s; }
// One sheet of cloud: x = how thick, y = how lit from the upper left.
vec2 sheet(vec2 p, float open){
  vec2 w=vec2(fbm(p*.7+time*.012), fbm(p*.7+31.));
  float d=fbm(p+w*1.1), e=fbm(p+w*1.1+vec2(-.13,.17));
  return vec2(smoothstep(open,open+.26,d), clamp(.55+(d-e)*3.4,0.,1.));
}
void main(){
  vec2 uv=gl_FragCoord.xy/size; float ar=size.x/size.y; vec2 p=vec2(uv.x*ar,uv.y);
  vec3 c=mix(low,top,smoothstep(-.1,1.05,uv.y));
  float open=mix(.80,.40,cover);
  vec2 far=sheet(vec2(p.x*1.5+time*.006, p.y*2.7-fall*.55), open);
  vec2 near=sheet(vec2(p.x*.75-time*.011+9., p.y*1.35-fall*1.25), open+.03);
  vec3 shade=mix(low,vec3(.62,.72,1.),.35);
  c=mix(c,mix(shade,vec3(1.),far.y),far.x*.42);
  // Near cloud keeps to the edges, so words stay readable.
  float edge=smoothstep(.12,.62,max(abs(uv.x-.5)*1.35,abs(uv.y-.5)*1.05+.03));
  c=mix(c,mix(shade,vec3(1.),near.y),near.x*mix(.12,.88,edge));
  // Air rushing past while you scroll.
  float streak=pow(noise(vec2(p.x*85.,p.y*1.6-fall*7.)),9.)*rush;
  c+=streak*.55;
  // A voice lights the cloud around it.
  vec2 q=p-vec2(lamp.x*ar,lamp.y); float l=exp(-dot(q,q)*9.)*voice;
  c+=l*mix(vec3(.12,.42,.62),vec3(.55,.4,.7),uv.x)*(.45+.8*max(far.x,near.x));
  c+=(hash(gl_FragCoord.xy)-.5)/200.;
  gl_FragColor=vec4(c,1.);
}`;
  const prog = gl.createProgram();
  for (const [type, src] of [[gl.VERTEX_SHADER, vert], [gl.FRAGMENT_SHADER, frag]]) { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); gl.attachShader(prog, s); }
  gl.linkProgram(prog);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) { canvas.remove(); return null; }
  gl.useProgram(prog);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0); gl.bindAttribLocation(prog, 0, 'a'); gl.vertexAttribPointer(gl.getAttribLocation(prog, 'a'), 2, gl.FLOAT, false, 0, 0);
  const u = Object.fromEntries(['size', 'time', 'fall', 'rush', 'cover', 'voice', 'top', 'low', 'lamp'].map(n => [n, gl.getUniformLocation(prog, n)]));
  let scale = .5; // clouds are soft, so half size looks the same and costs a quarter
  const fit = () => { canvas.width = Math.max(1, innerWidth * scale); canvas.height = Math.max(1, innerHeight * scale); gl.viewport(0, 0, canvas.width, canvas.height); };
  fit();
  canvas.addEventListener('webglcontextlost', () => canvas.remove());
  return {
    fit,
    get scale() { return scale; },
    set scale(v) { scale = v; fit(); },
    draw(s) {
      gl.uniform2f(u.size, canvas.width, canvas.height);
      for (const n of ['time', 'fall', 'rush', 'cover', 'voice']) gl.uniform1f(u[n], s[n]);
      gl.uniform3fv(u.top, s.colors.slice(0, 3)); gl.uniform3fv(u.low, s.colors.slice(3, 6)); gl.uniform2fv(u.lamp, s.lamp);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    },
  };
})();

// ---------- what the bar shows ----------
const bar = $('#tandem'), glass = $('.glass'), words = $('.words'), textEl = $('.text'), tail = $('.tail'), answer = $('.answer'), cloud = $('.cloud'), glow = $('.glow'), art = $('.art');
const tails = {
  mic: '<svg class="mic" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><rect x="7" y="1.5" width="6" height="10.5" rx="3"/><path d="M4 9.5a6 6 0 0 0 12 0M10 15.5v3"/></svg>',
  stop: '<span class="pill strong">Stop</span>',
  ask: '<span class="pill">Don’t</span><span class="pill strong allow">Allow</span>',
};
let shown = {};
function say({ text = '', tail: t = 'mic', done = '', pressed = false }) {
  const faint = !text && t === 'mic', line = faint ? 'Ask, or say what to do' : text;
  if (shown.line !== line) textEl.textContent = line;
  if (shown.faint !== faint) textEl.classList.toggle('faint', faint);
  if (shown.t !== t) tail.innerHTML = tails[t];
  if (shown.done !== done) { if (done) answer.textContent = done; answer.classList.toggle('on', !!done); }
  if (t === 'ask') $('.allow', tail).classList.toggle('down', pressed);
  shown = { line, faint, t, done };
  return done ? 56 + answer.offsetHeight + 18 : 56;
}

// The first screen: a request typed, worked on and finished, over and over.
const examples = [
  ['Open my latest invoice', 'Looking in Downloads', 'It’s open in Preview.'],
  ['Turn on dark mode', 'Opening System Settings', 'Dark mode is on.'],
  ['Find a table for two tonight', 'Searching the web', 'Three places have a table at 7.'],
];
function heroScript(t) {
  if (calm.matches) return { text: examples[0][0] };
  t -= 1.9; if (t < 0) return {};
  const [ask, doing, done] = examples[Math.floor(t / 9) % examples.length], s = t % 9;
  if (s < 2) return { text: ask.slice(0, Math.floor(s / 1.7 * ask.length)) };
  if (s < 2.5) return { text: ask };
  if (s < 3.3) return { text: 'Looking', tail: 'stop', working: true };
  if (s < 5) return { text: doing, tail: 'stop', working: true };
  return s < 8.4 ? { done } : {};
}

// ---------- the pinned scene. Everything is worked out from how far you've scrolled, so it runs backwards too. ----------
const track = $('.track'), desk = $('.desk'), dentist = $('#dentist'), messages = $('#messages'), typed = $('#typed'), sent = $('#sent'), send = $('#send'), pointer = $('#pointer'), sweep = $('.sweep'), calendar = $('.calendar');
const request = 'Move the dentist to Friday at 3 and tell Maya', note = sent.textContent;
let spots = null;
function measure() {
  const within = (el, x, y) => { let left = 0, top = 0, w = el.offsetWidth, h = el.offsetHeight; for (let e = el; e && e !== desk; e = e.offsetParent) { left += e.offsetLeft; top += e.offsetTop; } return [left + w * x, top + h * y]; };
  spots = { from: within($('#from'), .55, .5), to: within($('#to'), .55, .5), send: within(send, .5, .5), start: [desk.offsetWidth * .5, desk.offsetHeight + 60] };
}
function scene(p) {
  const s = spots, lift = ease(part(p, .27, .31)) * (1 - ease(part(p, .44, .48))), drag = ease(part(p, .30, .45));
  const dx = (s.to[0] - s.from[0]) * drag, dy = (s.to[1] - s.from[1]) * drag - Math.sin(drag * Math.PI) * 26;
  dentist.style.transform = `translate(${dx}px,${dy}px) rotate(${lift * Math.sin(drag * Math.PI) * -5}deg) scale(${1 + lift * .07})`;
  dentist.style.boxShadow = `0 ${lift * 22}px ${lift * 44}px rgb(30 50 200 / ${lift * .45})`;

  const enter = ease(part(p, -.09, .07));
  calendar.style.transform = calm.matches ? '' : `rotateX(${(1 - enter) * 24}deg) scale(${mix(.86, 1, enter)})`;
  const look = part(p, .13, .21);
  sweep.style.opacity = Math.sin(look * Math.PI); sweep.style.transform = `translateX(${mix(-70, 70, look)}%)`;

  const m = part(p, .49, .56), pop = m < 1 ? 1 - Math.pow(1 - m, 3) * Math.cos(m * 5) : 1;
  messages.style.opacity = clamp(m * 3); messages.style.transform = `scale(${mix(.55, 1, pop)}) translateY(${(1 - pop) * 60}px)`;
  const gone = p > .885; typed.textContent = gone ? '' : note.slice(0, Math.floor(part(p, .575, .69) * note.length));
  const b = part(p, .885, .92); sent.style.display = gone ? '' : 'none'; sent.style.transform = `scale(${mix(.7, 1, ease(b))})`; sent.style.opacity = b;

  let at = s.start; const go = (a, to, x, y) => { const t = ease(part(p, x, y)); return [mix(a[0], to[0], t), mix(a[1], to[1], t) - Math.sin(t * Math.PI) * 24]; };
  at = go(at, s.from, .19, .27); if (p > .27) at = [s.from[0] + dx, s.from[1] + dy]; if (p > .70) at = go(s.to, s.send, .70, .76);
  const click = p > .875 && p < .89 ? .8 : 1; send.style.transform = `scale(${click === 1 ? 1 : .9})`;
  pointer.style.opacity = part(p, .19, .22); pointer.style.transform = `translate(${at[0]}px,${at[1]}px) scale(${click})`;

  if (p < .13) return { text: request.slice(0, Math.floor(part(p, .0, .11) * request.length)) };
  const working = text => ({ text, tail: 'stop', working: true });
  if (p < .21) return working('Looking');
  if (p < .48) return working('Moving the dentist to Friday');
  if (p < .57) return working('Opening Messages');
  if (p < .70) return working('Writing to Maya');
  if (p < .76) return working('Checking with you first');
  if (p < .875) return { text: 'Click “Send” in Messages?', tail: 'ask', pressed: p > .855 };
  if (p < .91) return working('Sending');
  return { done: 'The dentist is on Friday at 3, and Maya knows.' };
}

// ---------- Esc ----------
const key = $('#esc'); let stopped = false, stoppedAt = 0, count = 0;
function pressEsc() {
  stopped = !stopped; stoppedAt = performance.now();
  key.setAttribute('aria-pressed', stopped); key.setAttribute('aria-label', stopped ? 'Start the animation again' : 'Escape: stop the animation');
}
key.addEventListener('click', pressEsc);
const down = on => key.classList.toggle('down', on);
key.addEventListener('pointerdown', () => down(true)); addEventListener('pointerup', () => down(false)); addEventListener('pointercancel', () => down(false));
addEventListener('keydown', e => { if (e.key === 'Escape' && !e.repeat) { down(true); pressEsc(); } });
addEventListener('keyup', e => { if (e.key === 'Escape') down(false); });
function stopScript(dt) {
  if (stopped) return { done: 'Stopped.' };
  count = (count + dt * 9) % 214;
  return { text: `Renaming photo ${Math.floor(count) + 1} of 214`, tail: 'stop', working: true };
}

// ---------- the travelling bar ----------
const docks = $$('.dock').map(el => ({ el, name: el.dataset.dock, section: el.closest('section'), icon: !el.classList.contains('dock-bar') }));
const x = new Spring(0, 95, 17), y = new Spring(0, 95, 17), w = new Spring(56, 210, 23), h = new Spring(56, 210, 23), size = new Spring(56, 210, 21), lean = new Spring(0, 60, 7), voice = new Spring(0, 260, 24);
let dock = null, shrunk = false, opened = 0;
cloud.addEventListener('click', () => { shrunk = !shrunk; lean.v += 60; });

function travel(now, dt, time, speed) {
  const middle = innerHeight * .55;
  const next = docks.find(d => { const r = d.section.getBoundingClientRect(); return r.top <= middle && r.bottom > middle; }) || dock || docks[0];
  const r = next.el.getBoundingClientRect();
  if (next !== dock) {
    if (dock) { const o = dock.el.getBoundingClientRect(); x.x += o.left + o.width / 2 - r.left - r.width / 2; y.x += o.top - r.top; lean.v += clamp((o.left - r.left) * .25, -90, 90); }
    else { y.x = calm.matches ? 0 : -r.top - 260; opened = now + 950; } // drops in from above
    dock = next; shrunk = false; x.to = y.to = 0;
  }
  let script = {};
  const p = track.getBoundingClientRect(), progress = -p.top / (p.height - innerHeight);
  if (p.top < innerHeight * 1.2 && p.bottom > -innerHeight * .2) { const s = scene(clamp(progress, -.2, 1)); if (dock.name === 'demo') script = s; }
  if (dock.name === 'hero') script = heroScript(time);
  if (dock.name === 'stop') script = stopScript(dt);
  const icon = dock.icon || shrunk || now < opened;
  const tall = say(script);
  w.to = icon ? (dock.icon ? r.width : 72) : r.width; h.to = icon ? w.to : tall; size.to = icon ? w.to : 40;
  // Speech, near enough: syllables inside phrases, with a pause for breath.
  const talking = dock.name === 'voice' && !stopped && !calm.matches;
  voice.to = talking ? Math.max(0, Math.sin(time * 1.1) + .55) * (.45 + .55 * Math.abs(Math.sin(time * 7.3) * Math.sin(time * 4.1 + 1))) * .8 : dock.name === 'voice' ? .5 : 0;
  lean.to = clamp(speed * -.006, -14, 14) + (script.working && !stopped ? Math.sin(time * 2.4) * 7 : 0) + (dock.icon && !stopped ? Math.sin(time * 1.3) * 3.5 : 0);
  for (const s of [x, y, w, h, size, lean, voice]) s.step(dt);

  const left = r.left + r.width / 2 + x.x - w.x / 2, topY = r.top + y.x;
  // While the scene is pinned the bar is pinned with it. Otherwise it belongs to the page, so scrolling never makes it shake.
  const pinned = dock.name === 'demo' && p.top <= 0 && p.bottom >= innerHeight;
  bar.style.position = pinned ? 'fixed' : 'absolute';
  bar.style.transform = `translate3d(${left}px,${topY + (pinned ? 0 : scrollY)}px,0)`;
  bar.style.width = w.x + 'px'; bar.style.height = h.x + 'px';
  const open = clamp((w.x - size.x - 30) / 150);
  glass.style.opacity = open; words.style.opacity = open; glass.style.borderRadius = words.style.borderRadius = Math.min(28, h.x / 2) + 'px';
  const inset = 8 * clamp(open);
  cloud.style.width = cloud.style.height = size.x + 'px';
  cloud.style.transform = `translate(${inset}px,${inset}px)`;
  art.style.transform = `rotate(${lean.x}deg) scale(${1 + voice.x * .07})`;
  glow.style.transform = `rotate(${lean.x}deg) scale(${1.05 + voice.x * .2})`; glow.style.opacity = clamp(voice.x * 1.1);
  return [clamp((left + size.x / 2) / innerWidth, -1, 2), 1 - (topY + size.x / 2) / innerHeight];
}

// ---------- headlines ----------
const canopies = $$('.canopy').map(el => ({ el, w: new Spring(50, 70, 11), last: 0 }));
function openCanopies(dt, time) {
  for (const c of canopies) {
    const r = c.el.getBoundingClientRect(), near = r.top < innerHeight * 1.3 && r.bottom > -innerHeight * .3;
    if (calm.matches) { if (!c.last) { c.el.style.setProperty('--w', 118); c.last = 118; } continue; }
    if (!near) continue;
    // Opens as it nears the middle and folds again on the way out.
    const m = (r.top + r.height / 2) / innerHeight, isTop = c.el.tagName === 'H1';
    c.w.to = isTop ? (time < 1 ? 50 : mix(118, 50, ease(part(m, .3, -.15)))) : mix(118, 50, Math.max(ease(part(m, .72, 1.02)), ease(part(m, .22, -.1))));
    const v = clamp(c.w.step(dt), 50, 126);
    if (Math.abs(v - c.last) > .15) { c.el.style.setProperty('--w', v.toFixed(1)); c.last = v; }
  }
}

// ---------- the loop ----------
const sections = $$('[data-sky]'); let colors = [...skies[0]], rush = 0, clock = 0, pace = 1, before = 0, lastY = scrollY, slow = 0, frames = 0, wasSlow = 0, tuned = false, drawnAt = -1;
function skyHere() {
  // Blend from one stretch of sky to the next around each section's edge.
  const at = innerHeight * .5; let c = skies[0];
  sections.forEach((s, i) => { if (!i) return; const t = ease(part(at - s.getBoundingClientRect().top, -innerHeight * .42, innerHeight * .06)); c = c.map((v, k) => mix(v, skies[i][k], t)); });
  return c;
}
/** Slower machines get a coarser sky instead of a slow page. If that doesn't help, the sky wasn't the reason, so it goes back. */
function tune(ms) {
  if (tuned || document.hidden) return;
  if (++frames < 30) return; // let things settle
  slow += ms; if (frames < 90) return;
  const average = slow / 61; slow = frames = 0;
  if (wasSlow) { if (average > wasSlow * .85) { sky.scale = .5; tuned = true; } else if (average > 24 && sky.scale > .25) { sky.scale *= .7; wasSlow = average; } else tuned = true; }
  else if (average > 24) { wasSlow = average; sky.scale = .35; }
}
function frame(now) {
  requestAnimationFrame(frame);
  const dt = Math.min(.05, (now - before) / 1000 || .016); before = now;
  pace += ((stopped ? 0 : 1) - pace) * Math.min(1, dt * 7); clock += dt * pace;
  const speed = (scrollY - lastY) / dt; lastY = scrollY;
  rush += ((stopped || calm.matches ? 0 : clamp(Math.abs(speed) / 3200)) - rush) * Math.min(1, dt * 6);
  if (!spots) measure();
  const lamp = travel(now, dt, clock, stopped ? 0 : speed);
  openCanopies(dt, clock);
  if (!sky) return;
  colors = skyHere();
  if (calm.matches) { const key = scrollY + innerWidth * 1e5 + innerHeight; if (key === drawnAt) return; drawnAt = key; }
  sky.draw({ time: calm.matches ? 0 : clock, fall: scrollY / innerHeight * (calm.matches ? 0 : .42), rush, cover: colors[6], voice: voice.x, colors, lamp });
  tune(dt * 1000);
}
addEventListener('resize', () => { spots = null; sky && sky.fit(); });
document.fonts.ready.then(() => { spots = null; });
requestAnimationFrame(frame);

$('#copy').addEventListener('click', async e => {
  const b = e.currentTarget;
  try { await navigator.clipboard.writeText($('#code').textContent); b.textContent = 'Copied'; }
  catch { getSelection().selectAllChildren($('#code')); b.textContent = 'Press ⌘C'; }
  setTimeout(() => { b.textContent = 'Copy'; }, 1800);
});
