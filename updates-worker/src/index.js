// D-Tools release server — https://d-tools.deweysworld.app
//   GET  /                 landing page (download + what's new + install help)
//   GET  /latest.json      update feed read by D-Tools (Settings → Updates)
//   GET  /dmg              latest DMG (first install)
//   GET  /latest-win.json  Windows update feed (read by D-Tools for Windows)
//   GET  /windows          latest Windows .exe (installs itself on first run)
//   GET  /files/<name>     immutable release files (zip / dmg)
//   PUT  /publish/<name>   upload a file          (Authorization: Bearer PUBLISH_TOKEN)
//   POST /publish/latest   set latest.json        (Authorization: Bearer PUBLISH_TOKEN)
//   POST /publish/latest-win  set latest-win.json (Authorization: Bearer PUBLISH_TOKEN)

const json = (obj, status = 200, extra = {}) =>
  new Response(JSON.stringify(obj, null, 2), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "access-control-allow-origin": "*", ...extra },
  });

function authorized(req, env) {
  const want = env.PUBLISH_TOKEN || "";
  const got = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!want || got.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= want.charCodeAt(i) ^ got.charCodeAt(i);
  return diff === 0;
}

const safeName = (n) => /^[A-Za-z0-9._-]{1,120}$/.test(n) && !n.includes("..");

async function latest(env, key = "latest.json") {
  const o = await env.RELEASES.get(key);
  return o ? JSON.parse(await o.text()) : null;
}

const isWindowsUA = (req) => /Windows NT/i.test(req.headers.get("user-agent") || "");

function esc(s) {
  return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function page(rel, win, origin, preferWin) {
  const v = rel ? esc(rel.version) : "";
  const wv = win ? esc(win.version) : "";
  const date = rel?.published ? new Date(rel.published).toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric" }) : "";
  const notes = rel?.notes
    ? rel.notes.split("\n").filter((l) => l.trim()).map((l) => `<li>${esc(l.replace(/^[-•]\s*/, ""))}</li>`).join("")
    : "<li>First release coming soon.</li>";
  const arrow = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3v12m0 0 5-5m-5 5-5-5M5 21h14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  const macBtn = rel ? `<a class="btn${preferWin ? " alt" : ""}" href="${origin}/dmg" download>${arrow}Download for Mac</a>` : "";
  const winBtn = win ? `<a class="btn${preferWin ? "" : " alt"}" href="${origin}/windows" download>${arrow}Download for Windows</a>` : "";
  const btns = preferWin ? winBtn + macBtn : macBtn + winBtn;
  const fine = [
    rel ? `Mac ${v} · Apple Silicon · macOS 14.2+` : "",
    win ? `Windows ${wv} · Windows 10 &amp; 11 (64-bit)` : "",
  ].filter(Boolean).join("<br>");
  const dl = rel || win
    ? `<div class="btns">${btns}</div><p class="fine">Free · ${fine}</p>`
    : `<span class="btn off">Coming soon</span>`;
  const features = [
    ["tray.svg", "Liquid Glass shelf", "Drag anything to any screen corner. Park files, then drop them into any app. Pinned shelves stay across restarts."],
    ["speaker.svg", "Per-app volume", "Turn Spotify down while Zoom stays loud. Send one app to AirPods, boost lectures with Voice Boost, mute every mic with ⌥⌘M."],
    ["plane.svg", "FlexDrop built in", "Big PIN and QR code in one click. Expiry, burn-after-read, passwords, and a ping when someone downloads. On Mac and Windows."],
    ["phone.svg", "Phone → Mac", "Scan a QR code and send photos from your phone, on the same Wi-Fi or from anywhere in the world."],
    ["wand.svg", "File tools everywhere", "Compress, convert, resize, OCR, PDF merge/split, video to MP4, right from Finder or File Explorer. Mac adds Thai OCR, background removal and GIFs."],
    ["update.svg", "Always up to date", "New versions install themselves quietly in the background. No re-downloading, no reinstalling."],
  ];
  const icons = {
    "tray.svg": '<path d="M4 13h4l2 3h4l2-3h4M4 13l2.5-7h11L20 13v5a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2z"/>',
    "speaker.svg": '<path d="M4 9v6h4l5 4V5L8 9zM16.5 8.5a5 5 0 0 1 0 7M19 6a8.5 8.5 0 0 1 0 12"/>',
    "plane.svg": '<path d="M21 3 3 10.5l7 2.5 2.5 7z"/><path d="m10 13 4-4"/>',
    "phone.svg": '<rect x="6" y="2.5" width="12" height="19" rx="2.5"/><path d="M11 18.5h2"/>',
    "wand.svg": '<path d="m4 20 11-11M14 4v2M18 8h2M17.5 4.5l-1.4 1.4M19.5 11l-1.4-1.4"/>',
    "update.svg": '<path d="M20 12a8 8 0 1 1-2.3-5.7M20 4v5h-5"/>',
  };
  const cards = features.map(([i, t, d]) => `<div class="feat glass"><div class="ficon"><svg viewBox="0 0 24 24">${icons[i]}</svg></div><h3>${t}</h3><p>${d}</p></div>`).join("");

  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>D-Tools for Mac and Windows: shelf, per-app volume, FlexDrop and file tools</title>
<meta name="description" content="D-Tools is free. On Mac: a Liquid Glass drag shelf, per-app volume, FlexDrop sharing, Phone → Mac and file tools. On Windows: FlexDrop sharing and right-click file tools.">
<meta property="og:title" content="D-Tools for Mac and Windows"><meta property="og:image" content="${origin}/files/icon.png">
<link rel="icon" href="${origin}/files/icon.png"><link rel="apple-touch-icon" href="${origin}/files/icon.png">
<style>
:root{color-scheme:light dark;--fg:#0b0c10;--muted:#5d6270;--glass:rgba(255,255,255,.55);--edge:rgba(255,255,255,.7);--accent:#3b6cff;--accent2:#8b5cf6;--bg:#f3f5fb}
@media (prefers-color-scheme:dark){:root{--fg:#f4f6fb;--muted:#a3a9b8;--glass:rgba(28,30,40,.55);--edge:rgba(255,255,255,.14);--bg:#07080d}}
*{box-sizing:border-box}html{scroll-behavior:smooth}
body{margin:0;background:var(--bg);color:var(--fg);font:17px/1.55 -apple-system,BlinkMacSystemFont,"SF Pro Text","Inter",system-ui,sans-serif;-webkit-font-smoothing:antialiased;overflow-x:hidden}
.blob{position:fixed;inset:auto;filter:blur(80px);opacity:.55;z-index:-1;border-radius:50%}
.b1{width:620px;height:620px;background:#4f7dff;top:-220px;left:-160px}.b2{width:520px;height:520px;background:#a35cff;top:-120px;right:-180px}
.b3{width:480px;height:480px;background:#22c3ff;top:620px;left:30%;opacity:.25}
.glass{background:var(--glass);backdrop-filter:blur(28px) saturate(1.6);-webkit-backdrop-filter:blur(28px) saturate(1.6);border:1px solid var(--edge);box-shadow:0 20px 60px rgba(0,0,0,.10),inset 0 1px 0 rgba(255,255,255,.35)}
nav{position:sticky;top:12px;z-index:9;margin:12px auto 0;max-width:1060px;width:calc(100% - 24px);border-radius:18px;display:flex;align-items:center;justify-content:space-between;padding:10px 12px 10px 16px}
.brand{display:flex;gap:10px;align-items:center;font-weight:700;letter-spacing:-.01em}.brand img{width:32px;height:32px;margin:-2px}
nav a.small{font-size:15px;font-weight:600;color:#fff;background:var(--fg);padding:8px 14px;border-radius:11px;text-decoration:none}
@media (prefers-color-scheme:dark){nav a.small{color:#000}}
.wrap{max-width:1060px;margin:auto;padding:0 22px}
.hero{text-align:center;padding:84px 0 40px}
.appicon{width:150px;height:150px;filter:drop-shadow(0 24px 40px rgba(60,80,200,.35))}
h1{font-size:clamp(42px,7vw,76px);line-height:1.02;letter-spacing:-.035em;margin:26px 0 14px;font-weight:800}
.grad{background:linear-gradient(90deg,var(--accent),var(--accent2));-webkit-background-clip:text;background-clip:text;color:transparent}
.lede{font-size:clamp(18px,2.2vw,22px);color:var(--muted);max-width:640px;margin:0 auto 32px}
.btn{display:inline-flex;align-items:center;gap:10px;font-weight:650;font-size:18px;color:#fff;text-decoration:none;padding:16px 28px;border-radius:16px;
 background:linear-gradient(180deg,#4b7bff,#2f5cf0);box-shadow:0 14px 34px rgba(47,92,240,.42),inset 0 1px 0 rgba(255,255,255,.35);transition:transform .15s,box-shadow .15s}
.btn:hover{transform:translateY(-2px);box-shadow:0 18px 40px rgba(47,92,240,.5),inset 0 1px 0 rgba(255,255,255,.35)}
.btn svg{width:20px;height:20px}.btn.off{background:#8886;box-shadow:none}
.btns{display:flex;gap:12px;justify-content:center;flex-wrap:wrap}
.btn.alt{color:var(--fg);background:var(--glass);border:1px solid var(--edge);box-shadow:0 10px 26px rgba(0,0,0,.08);backdrop-filter:blur(20px);-webkit-backdrop-filter:blur(20px)}
.btn.alt:hover{box-shadow:0 14px 30px rgba(0,0,0,.12)}
.os{display:inline-block;font-size:12px;font-weight:700;letter-spacing:.02em;text-transform:uppercase;color:var(--accent);margin-bottom:6px}
.three{display:grid;grid-template-columns:1fr 1fr 1fr;gap:16px}
@media (max-width:820px){.three{grid-template-columns:1fr}}
.fine{color:var(--muted);font-size:14px;margin:14px 0 0}
/* menu-bar mock */
.mock{margin:56px auto 0;max-width:820px;border-radius:26px;padding:14px;text-align:left}
.bar{display:flex;justify-content:flex-end;gap:16px;align-items:center;font-size:13px;color:var(--muted);padding:2px 8px 12px}
.bar b{color:var(--fg);background:rgba(59,108,255,.18);padding:2px 8px;border-radius:6px}
.panes{display:grid;grid-template-columns:1.1fr .9fr;gap:14px}
.pane{border-radius:20px;padding:16px}
.row{display:flex;align-items:center;gap:12px;padding:9px 0}
.ai{width:30px;height:30px;border-radius:8px;flex:none}
.track{flex:1;height:7px;border-radius:9px;background:rgba(127,127,127,.22);position:relative;overflow:hidden}
.track i{position:absolute;inset:0 auto 0 0;border-radius:9px;background:linear-gradient(90deg,#4b7bff,#7c5cff)}
.lab{font-size:13px;font-weight:600;width:74px}.pct{font-size:12px;color:var(--muted);width:34px;text-align:right}
.drop{border:2px dashed rgba(127,127,127,.35);border-radius:16px;height:100%;min-height:170px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px;color:var(--muted);font-size:14px}
.tiles{display:flex;gap:10px}.tile{width:52px;height:62px;border-radius:10px;background:linear-gradient(160deg,#fff,#dfe6ff);box-shadow:0 6px 14px rgba(0,0,0,.12)}
.tile:nth-child(2){transform:rotate(6deg);background:linear-gradient(160deg,#ffe6f1,#ffd0e2)}.tile:nth-child(3){transform:rotate(-5deg);background:linear-gradient(160deg,#e3fff2,#c9f5df)}
section{padding:70px 0 10px}
h2{font-size:clamp(30px,4vw,44px);letter-spacing:-.03em;margin:0 0 10px;text-align:center}
.sec-lede{color:var(--muted);text-align:center;margin:0 auto 36px;max-width:560px}
.grid{display:grid;grid-template-columns:repeat(3,1fr);gap:16px}
.feat{border-radius:22px;padding:22px}
.ficon{width:44px;height:44px;border-radius:12px;display:grid;place-items:center;background:linear-gradient(160deg,#4b7bff,#8b5cf6);margin-bottom:14px}
.ficon svg{width:24px;height:24px;fill:none;stroke:#fff;stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round}
.feat h3{margin:0 0 6px;font-size:19px;letter-spacing:-.01em}.feat p{margin:0;color:var(--muted);font-size:15.5px}
.two{display:grid;grid-template-columns:1fr 1fr;gap:16px}
.box{border-radius:22px;padding:24px}.box h3{margin:0 0 10px;font-size:20px}
ol,ul{margin:0;padding-left:22px}li{margin:6px 0;color:var(--muted)}li b{color:var(--fg)}
.cta{text-align:center;padding:80px 0 40px}
footer{color:var(--muted);font-size:14px;text-align:center;padding:30px 0 50px}
@media (max-width:820px){.grid{grid-template-columns:1fr 1fr}.panes,.two{grid-template-columns:1fr}}
@media (max-width:560px){.grid{grid-template-columns:1fr}.hero{padding-top:56px}}
</style></head><body>
<div class="blob b1"></div><div class="blob b2"></div><div class="blob b3"></div>
<nav class="glass"><div class="brand"><img src="${origin}/files/icon.png" alt="">D-Tools</div>${(preferWin && win) || (!rel && win) ? `<a class="small" href="${origin}/windows" download>Download</a>` : rel ? `<a class="small" href="${origin}/dmg" download>Download</a>` : ""}</nav>
<main class="wrap">
 <div class="hero">
  <img class="appicon" src="${origin}/files/icon.png" alt="D-Tools app icon">
  <h1>Your computer,<br><span class="grad">a little more magic.</span></h1>
  <p class="lede">A Liquid Glass shelf, per-app volume, FlexDrop sharing and everyday file tools, quietly living in your menu bar. Now on Windows too.</p>
  ${dl}
  <div class="mock glass" aria-hidden="true">
   <div class="bar"><span>Wi-Fi</span><span>100%</span><b>⧉ D-Tools</b><span>Wed 9:41</span></div>
   <div class="panes">
    <div class="pane glass">
     <div class="row"><div class="ai" style="background:linear-gradient(160deg,#1ed760,#13a74a)"></div><span class="lab">Spotify</span><div class="track"><i style="width:38%"></i></div><span class="pct">38%</span></div>
     <div class="row"><div class="ai" style="background:linear-gradient(160deg,#4aa8ff,#2d6bff)"></div><span class="lab">Zoom</span><div class="track"><i style="width:100%"></i></div><span class="pct">100%</span></div>
     <div class="row"><div class="ai" style="background:linear-gradient(160deg,#5ac8fa,#2e7cf6)"></div><span class="lab">Safari</span><div class="track"><i style="width:72%"></i></div><span class="pct">72%</span></div>
     <div class="row"><div class="ai" style="background:linear-gradient(160deg,#06c755,#04a547)"></div><span class="lab">LINE</span><div class="track"><i style="width:0%"></i></div><span class="pct">Muted</span></div>
    </div>
    <div class="pane glass"><div class="drop"><div class="tiles"><div class="tile"></div><div class="tile"></div><div class="tile"></div></div>Drop anything here</div></div>
   </div>
  </div>
 </div>

 <section id="features">
  <h2>Small tools. Every day.</h2>
  <p class="sec-lede">Everything stays on your computer and works offline, except the sharing you choose to do.</p>
  <div class="grid">${cards}</div>
 </section>

 <section id="install">
  <h2>Get started in a minute</h2>
  <p class="sec-lede">D-Tools is a small indie app, so your computer asks you to confirm the first time.</p>
  <div class="three">
   <div class="box glass"><span class="os">Mac</span><h3>Install</h3><ol>
    <li>Click <b>Download for Mac</b> and open the DMG.</li>
    <li>Drag <b>D-Tools</b> into <b>Applications</b> and open it.</li>
    <li>If macOS can’t verify it: <b>System Settings → Privacy &amp; Security</b> → <b>Open Anyway</b>.</li>
    <li>Allow the permissions it asks for. <b>System Audio Recording</b> powers per-app volume.</li>
   </ol></div>
   <div class="box glass"><span class="os">Windows</span><h3>Install</h3><ol>
    <li>Click <b>Download for Windows</b> and open <b>D-Tools.exe</b>.</li>
    <li>If Windows shows <b>“Windows protected your PC”</b>: <b>More info</b> → <b>Run anyway</b>.</li>
    <li>It installs itself (no admin needed) and appears by the clock. Click the icon to start.</li>
    <li>Right-click files → <b>Show more options</b> → <b>D-Tools</b> for file tools.</li>
   </ol></div>
   <div class="box glass"><h3>What’s new${v ? " in " + v : ""}</h3><ul>${notes}</ul>${win?.notes ? `<h3 style="margin-top:16px">On Windows</h3><ul>${win.notes.split("\n").filter((l) => l.trim()).map((l) => `<li>${esc(l.replace(/^[-•]\s*/, ""))}</li>`).join("")}</ul>` : ""}</div>
  </div>
 </section>

 <div class="cta">
  <h2>Ready when you are.</h2>
  <p class="sec-lede">Free. Updates itself. Gentle on your battery.</p>
  ${dl}
 </div>
</main>
<footer>Made by Dewey’s World · © 2026 Dewey’s World. All rights reserved.<br>D-Tools isn’t affiliated with Apple or Microsoft. Mac and macOS are trademarks of Apple Inc. Windows is a trademark of Microsoft Corporation.</footer>
</body></html>`;
}


// ---- Google sign-in for D-Tools (FlexDrop account) ----
// D-Tools opens /signin?state=…; after Google sign-in the page hands the Firebase
// refresh token back to the app via dtools://auth?state=…#rt=… (fragment: never sent to a server).
const FIREBASE_CONFIG = {
  apiKey: "AIzaSyCkkS7Ma4VpRe9O0rQsu_XmRyF2nkKlBkc",
  authDomain: "deweytng.firebaseapp.com",
  projectId: "deweytng",
  appId: "1:456218807748:web:747b58017c0e5ee9932891",
};

function signinPage(origin, state, win) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>Sign in · D-Tools</title><link rel="icon" href="${origin}/files/icon.png">
<style>
:root{color-scheme:light dark;--fg:#0b0c10;--muted:#5d6270;--glass:rgba(255,255,255,.6);--edge:rgba(255,255,255,.75);--bg:#f3f5fb}
@media (prefers-color-scheme:dark){:root{--fg:#f4f6fb;--muted:#a3a9b8;--glass:rgba(28,30,40,.6);--edge:rgba(255,255,255,.14);--bg:#07080d}}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--fg);font:16px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif}
.blob{position:fixed;filter:blur(80px);opacity:.5;border-radius:50%;z-index:-1}
.b1{width:520px;height:520px;background:#4f7dff;top:-200px;left:-120px}.b2{width:480px;height:480px;background:#a35cff;bottom:-200px;right:-140px}
.card{width:min(380px,calc(100vw - 40px));text-align:center;padding:34px 28px;border-radius:28px;background:var(--glass);border:1px solid var(--edge);
 backdrop-filter:blur(28px) saturate(1.6);-webkit-backdrop-filter:blur(28px) saturate(1.6);box-shadow:0 24px 70px rgba(0,0,0,.14)}
img{width:84px;height:84px;filter:drop-shadow(0 14px 24px rgba(60,80,200,.35))}
h1{font-size:24px;margin:14px 0 6px;letter-spacing:-.02em}p{color:var(--muted);margin:0 0 22px;font-size:15px}
button{width:100%;display:flex;align-items:center;justify-content:center;gap:10px;font:600 16px -apple-system,system-ui;padding:13px;border-radius:14px;cursor:pointer;
 border:1px solid rgba(127,127,127,.3);background:#fff;color:#1f1f1f;box-shadow:0 2px 8px rgba(0,0,0,.08)}
button:disabled{opacity:.6}.g{width:20px;height:20px}
.ok{color:#16a34a;font-weight:600}.err{color:#dc2626}
a.open{display:inline-block;margin-top:14px;color:#3b6cff;font-weight:600;text-decoration:none}
.fine{font-size:12.5px;margin-top:18px}
</style></head><body><div class="blob b1"></div><div class="blob b2"></div>
<div class="card"><img src="${origin}/files/icon.png" alt="">
<h1>Sign in for bigger uploads</h1>
<p id="msg">Sign in with Google so D-Tools can send FlexDrop files up to 500 MB.</p>
<button id="go"><svg class="g" viewBox="0 0 48 48"><path fill="#FFC107" d="M43.6 20.5H42V20H24v8h11.3C33.7 32.7 29.2 36 24 36c-6.6 0-12-5.4-12-12s5.4-12 12-12c3.1 0 5.8 1.2 7.9 3.1l5.7-5.7C34 6.1 29.3 4 24 4 12.9 4 4 12.9 4 24s8.9 20 20 20 20-8.9 20-20c0-1.2-.1-2.3-.4-3.5z"/><path fill="#FF3D00" d="m6.3 14.7 6.6 4.8C14.7 15.1 19 12 24 12c3.1 0 5.8 1.2 7.9 3.1l5.7-5.7C34 6.1 29.3 4 24 4 16.3 4 9.7 8.3 6.3 14.7z"/><path fill="#4CAF50" d="M24 44c5.2 0 9.9-2 13.4-5.2l-6.2-5.2C29.2 35.1 26.7 36 24 36c-5.2 0-9.6-3.3-11.3-8l-6.5 5C9.5 39.6 16.2 44 24 44z"/><path fill="#1976D2" d="M43.6 20.5H42V20H24v8h11.3c-.8 2.2-2.2 4.2-4.1 5.6l6.2 5.2C37 39.2 44 34 44 24c0-1.2-.1-2.3-.4-3.5z"/></svg>Continue with Google</button>
<div id="after"></div>
<p class="fine">${win ? "D-Tools only keeps a sign-in token on this PC, encrypted with your Windows account." : "D-Tools only keeps a sign-in token on your Mac, in its Keychain."} Your password never touches D-Tools.</p>
</div>
<script src="https://www.gstatic.com/firebasejs/8.10.1/firebase-app.js"></script>
<script src="https://www.gstatic.com/firebasejs/8.10.1/firebase-auth.js"></script>
<script>
const STATE = ${JSON.stringify(state)};
const WIN = ${win ? "true" : "false"};
firebase.initializeApp(${JSON.stringify(FIREBASE_CONFIG)});
firebase.auth().setPersistence(firebase.auth.Auth.Persistence.NONE);
const go = document.getElementById('go'), msg = document.getElementById('msg'), after = document.getElementById('after');
function handBack(user) {
  const f = new URLSearchParams({ rt: user.refreshToken, email: user.email || '', name: user.displayName || '' });
  // Windows browsers can drop the #fragment when opening an app link, so D-Tools for Windows reads the query.
  const link = WIN ? 'dtools://auth?state=' + encodeURIComponent(STATE) + '&' + f.toString()
                   : 'dtools://auth?state=' + encodeURIComponent(STATE) + '#' + f.toString();
  msg.innerHTML = '<span class="ok">Signed in as ' + (user.email || 'your Google account').replace(/[<>&]/g,'') + '.</span><br>Returning to D-Tools…';
  go.style.display = 'none';
  after.innerHTML = '<a class="open" href="' + link + '">Open D-Tools</a>';
  location.href = link;
}
go.onclick = () => {
  if (!STATE) { msg.innerHTML = '<span class="err">Start sign-in from D-Tools (Settings → FlexDrop Account).</span>'; return; }
  go.disabled = true;
  firebase.auth().signInWithPopup(new firebase.auth.GoogleAuthProvider())
    .then(r => handBack(r.user))
    .catch(e => {
      go.disabled = false;
      const c = e && e.code;
      if (c === 'auth/popup-closed-by-user' || c === 'auth/cancelled-popup-request') return;
      msg.innerHTML = '<span class="err">' + (c === 'auth/unauthorized-domain'
        ? 'This page isn’t allowed to sign in yet (add d-tools.deweysworld.app in Firebase → Authentication → Authorized domains).'
        : c === 'auth/popup-blocked' ? 'Allow pop-ups for this page, then try again.' : 'Couldn’t sign in. Try again.') + '</span>';
    });
};
</script></body></html>`;
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const path = url.pathname;

    if (req.method === "GET" && (path === "/latest.json" || path === "/latest")) {
      const rel = await latest(env);
      return rel ? json(rel, 200, { "cache-control": "public, max-age=60" }) : json({ error: "no release yet" }, 404);
    }

    if (req.method === "GET" && (path === "/latest-win.json" || path === "/latest-win")) {
      const rel = await latest(env, "latest-win.json");
      return rel ? json(rel, 200, { "cache-control": "public, max-age=60" }) : json({ error: "no release yet" }, 404);
    }

    if (req.method === "GET" && (path === "/windows" || path === "/exe")) {
      const rel = await latest(env, "latest-win.json");
      if (!rel?.exe) return new Response("No Windows release yet", { status: 404 });
      return Response.redirect(`${url.origin}/files/${rel.exe}`, 302);
    }

    if (req.method === "GET" && path === "/dmg") {
      const rel = await latest(env);
      if (!rel?.dmg) return new Response("No release yet", { status: 404 });
      return Response.redirect(`${url.origin}/files/${rel.dmg}`, 302);
    }

    if (req.method === "GET" && path.startsWith("/files/")) {
      const name = decodeURIComponent(path.slice(7));
      if (!safeName(name)) return new Response("Not found", { status: 404 });
      const obj = await env.RELEASES.get(name);
      if (!obj) return new Response("Not found", { status: 404 });
      const type = name.endsWith(".dmg") ? "application/x-apple-diskimage"
        : name.endsWith(".zip") ? "application/zip" : name.endsWith(".png") ? "image/png"
        : name.endsWith(".exe") ? "application/vnd.microsoft.portable-executable" : "application/octet-stream";
      const headers = { "content-type": type, "cache-control": "public, max-age=31536000, immutable", etag: obj.httpEtag };
      if (!name.endsWith(".png")) headers["content-disposition"] = `attachment; filename="${name.endsWith(".exe") ? "D-Tools.exe" : name}"`;
      return new Response(obj.body, { headers });
    }

    if (path.startsWith("/publish/")) {
      if (!authorized(req, env)) return json({ error: "unauthorized" }, 401);
      const name = decodeURIComponent(path.slice(9));
      if (req.method === "POST" && name === "latest") {
        const rel = await req.json();
        if (!Number.isInteger(rel.build) || !rel.zip || !rel.dmg || !safeName(rel.zip) || !safeName(rel.dmg))
          return json({ error: "need integer build, zip, dmg" }, 400);
        const full = {
          build: rel.build, version: String(rel.version || ""), notes: String(rel.notes || "").slice(0, 4000),
          url: `${url.origin}/files/${rel.zip}`, dmg: rel.dmg, zip: rel.zip, published: new Date().toISOString(),
        };
        await env.RELEASES.put("latest.json", JSON.stringify(full));
        return json(full);
      }
      if (req.method === "POST" && name === "latest-win") {
        const rel = await req.json();
        if (!Number.isInteger(rel.build) || !rel.exe || !safeName(rel.exe) || !/^[0-9a-f]{64}$/i.test(rel.sha256 || ""))
          return json({ error: "need integer build, exe, sha256" }, 400);
        const obj = await env.RELEASES.head(rel.exe);
        if (!obj) return json({ error: "upload the exe first" }, 400);
        const full = {
          build: rel.build, version: String(rel.version || ""), notes: String(rel.notes || "").slice(0, 4000),
          url: `${url.origin}/files/${rel.exe}`, exe: rel.exe, sha256: rel.sha256.toLowerCase(), size: obj.size,
          published: new Date().toISOString(),
        };
        await env.RELEASES.put("latest-win.json", JSON.stringify(full));
        return json(full);
      }
      if (req.method === "PUT" && safeName(name)) {
        await env.RELEASES.put(name, req.body);
        return json({ ok: true, name });
      }
      return json({ error: "bad request" }, 400);
    }

    if (req.method === "GET" && path === "/signin") {
      const st = url.searchParams.get("state") || "";
      const state = /^[A-Za-z0-9_-]{16,64}$/.test(st) ? st : "";
      return new Response(signinPage(url.origin, state, url.searchParams.get("p") === "win"), {
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store", "referrer-policy": "no-referrer",
                   "content-security-policy": "frame-ancestors 'none'" },
      });
    }

    if (req.method === "GET" && (path === "/" || path === "/index.html")) {
      const [mac, win] = await Promise.all([latest(env), latest(env, "latest-win.json")]);
      return new Response(page(mac, win, url.origin, isWindowsUA(req)), {
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=60", vary: "user-agent" },
      });
    }
    return new Response("Not found", { status: 404 });
  },
};
