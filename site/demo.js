// The /demo page: the homepage's menu bar panel, driven by sample devices instead of real ones.
// It never asks for the camera or mic, never plays sound, and sends nothing anywhere.
(() => {
  const root = document.getElementById("demo-panel");
  if (!root) return;
  const log = document.getElementById("demo-log");
  const menubar = document.getElementById("demo-menubar-icon");
  const keys = document.querySelectorAll("[data-scenario]");

  const KIND = {
    "Cam Link 4K": "USB",
    "FaceTime HD Camera": "Built-in",
    "Shure MV7": "USB",
    "MacBook Pro Microphone": "Built-in",
    "AirPods Pro": "Bluetooth",
    "Studio Display Speakers": "USB",
    "MacBook Pro Speakers": "Built-in",
  };
  const SETUPS = {
    Studio: { camera: "Cam Link 4K", mic: "Shure MV7", speaker: "Studio Display Speakers" },
    Desk: { camera: "FaceTime HD Camera", mic: "MacBook Pro Microphone", speaker: "MacBook Pro Speakers" },
  };
  const ALL = ["Cam Link 4K", "FaceTime HD Camera", "Shure MV7", "MacBook Pro Microphone", "Studio Display Speakers", "MacBook Pro Speakers"];
  const MICS = ["Shure MV7", "MacBook Pro Microphone", "AirPods Pro"];

  const SCENARIOS = {
    ready: () => ({ mic: "Shure MV7", speaker: "Studio Display Speakers", connected: [...ALL], dark: false, liveIn: "" }),
    airpods: () => ({ mic: "AirPods Pro", speaker: "AirPods Pro", connected: [...ALL, "AirPods Pro"], dark: false, liveIn: "Zoom",
      events: ["9:58 AM · AirPods Pro connected and took the mic and sound"] }),
    unplugged: () => ({ mic: "MacBook Pro Microphone", speaker: "Studio Display Speakers", connected: ALL.filter((d) => d !== "Shure MV7"), dark: false, liveIn: "",
      events: ["9:02 AM · Shure MV7 unplugged", "9:02 AM · Mic fell back to MacBook Pro Microphone"] }),
    dark: () => ({ mic: "Shure MV7", speaker: "Studio Display Speakers", connected: [...ALL], dark: true, liveIn: "" }),
  };

  let s;
  let ui;

  function start(name) {
    s = { setup: "Studio", camera: "Cam Link 4K", events: [], ...SCENARIOS[name]() };
    s.events = [...(s.events || []), "8:40 AM · Studio setup picked: its devices are plugged in"].reverse();
    ui = { compare: false, record: false, history: false, setups: false, testing: false };
    keys.forEach((k) => k.setAttribute("aria-pressed", String(k.dataset.scenario === name)));
    render();
  }

  const has = (d) => s.connected.includes(d);
  const kind = (d) => KIND[d] || "USB";
  const esc = (t) => String(t).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const callMode = () => s.mic === "AirPods Pro" && s.liveIn;

  function say(text) {
    log.innerHTML = text;
  }
  function note(event) {
    s.events.unshift("now · " + event);
  }

  function issues() {
    const want = SETUPS[s.setup];
    const list = [];
    if (s.speaker !== want.speaker) list.push({ kind: "speaker", want: want.speaker, have: s.speaker });
    if (s.mic !== want.mic) list.push({ kind: "mic", want: want.mic, have: s.mic, missing: !has(want.mic) });
    if (!has(want.camera)) list.push({ kind: "camera", want: want.camera, missing: true });
    return list;
  }

  function verdict() {
    const list = issues();
    const fixable = list.filter((i) => !i.missing);
    const missing = list.find((i) => i.missing);
    if (!list.length && !s.dark) {
      return { led: "go", label: "Ready", title: `Everything matches your ${s.setup} setup`, body: "Camera, mic, and speakers are the ones you saved.", acts: [] };
    }
    if (!list.length) {
      return { led: "ca", label: "Check your light", title: "Your face is too dark", body: "You’re backlit. Face a window or lamp, or add a light in front of you.",
        acts: [{ id: "light", text: "I added a light", pri: true }, { id: "tips", text: "Lighting tips", href: "/zoom-lighting" }] };
    }
    if (missing) {
      const other = s.setup === "Studio" ? "Desk" : "Studio";
      const fallback = missing.kind === "mic" ? `, so it fell back to ${s.mic}` : "";
      return { led: "ca", label: "Not ready", title: `${missing.want} isn’t plugged in`, body: `Your Mac doesn’t see it on USB at all${fallback}.`,
        acts: [{ id: "replug", text: "I plugged it back in", pri: true }, { id: "use:" + other, text: `Use ${other} setup` }] };
    }
    const first = fixable[0];
    const title = first.kind === "speaker" ? `Sound is going to ${first.have}, not ${first.want}` : `Mic is ${first.have}, not ${first.want}`;
    const more = fixable.length > 1 ? `The mic switched to ${s.mic} too.` : `Everything else matches your ${s.setup} setup.`;
    const fix = fixable.length > 1 ? { id: "use:" + s.setup, text: `Switch back to ${s.setup}`, pri: true } : { id: "switch:" + first.kind, text: `Switch to ${first.want}`, pri: true };
    return { led: "ca", label: "Not ready", title, body: more, acts: [fix, { id: "keep", text: first.have === "AirPods Pro" ? "Keep AirPods" : "Keep it" }] };
  }

  function checks() {
    const rows = [
      { ok: true, name: "Camera", text: `${s.camera} · 1920×1080 at 30 fps` },
      s.mic === "AirPods Pro"
        ? { ok: false, name: "Microphone", text: "AirPods Pro · 24 kHz in call mode. Use a wired or built-in mic for recording." }
        : { ok: true, name: "Microphone", text: `${s.mic} · 48 kHz` },
      { ok: true, name: "Disk space", text: "78 GB free" },
      { ok: true, name: "Power", text: "On power adapter" },
    ];
    if (s.dark) rows.push({ ok: false, name: "Light", text: "Your face is dark. Add light in front of you." });
    return rows;
  }

  const ICON = {
    camera: '<svg viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.4"><rect x="2" y="5" width="10" height="8" rx="1.5"></rect><path d="m12 8 4-2v6l-4-2"></path></svg>',
    mic: '<svg viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.4"><rect x="6.5" y="2.5" width="5" height="8" rx="2.5"></rect><path d="M4 9a5 5 0 0 0 10 0M9 14v2"></path></svg>',
    speaker: '<svg viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M3 7h3l4-3v10l-4-3H3Z"></path><path d="M12.5 6.5a3.5 3.5 0 0 1 0 5M14.5 4.5a6.4 6.4 0 0 1 0 9"></path></svg>',
    chevron: '<svg viewBox="0 0 12 12"><path d="M4.2 2.4 8 6l-3.8 3.6" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"></path></svg>',
  };
  const meter = (id) => `<span class="meter" data-meter="${esc(id)}">${"<i></i>".repeat(8)}</span>`;
  const btn = (id, text, cls = "b sm") => `<button type="button" class="${cls}" data-act="${esc(id)}">${esc(text)}</button>`;

  function render() {
    const v = verdict();
    const dark = matchMedia("(prefers-color-scheme: dark)").matches;
    const tips = s.dark ? "💡 Face is too dark · add light in front" : "💡 Light and framing look good";
    const missing = [SETUPS[s.setup].camera, SETUPS[s.setup].mic, SETUPS[s.setup].speaker, "Shure MV7"].filter((d, i, a) => a.indexOf(d) === i && !has(d) && d !== "AirPods Pro");
    const rec = checks();
    const toCheck = rec.filter((r) => !r.ok).length;
    let h = "";
    h += `<div class="fas"><div class="fh"><span class="np"><i></i>FRAME</span><span class="ts">${esc(s.setup)} setup</span></div>`;
    h += `<div class="cam${s.dark ? " dim" : ""}"><span class="w"></span><span class="lamp"></span>`;
    h += '<svg class="sitter" viewBox="0 0 160 90" preserveAspectRatio="xMidYMax meet" aria-hidden="true"><circle cx="80" cy="44" r="15"></circle><path d="M46 90c2-17 16-27 34-27s32 10 34 27Z"></path></svg>';
    h += `<button type="button" class="fsb" data-act="preview" title="Record preview">⤢</button>`;
    h += '<svg viewBox="0 0 160 90" preserveAspectRatio="none" aria-hidden="true"><g stroke="#fff" stroke-opacity=".2" stroke-width=".4"><line x1="53.3" y1="0" x2="53.3" y2="90"></line><line x1="106.7" y1="0" x2="106.7" y2="90"></line><line x1="0" y1="30" x2="160" y2="30"></line><line x1="0" y1="60" x2="160" y2="60"></line></g></svg></div>';
    h += `<div class="labs"><span class="lo">${tips}</span><span class="ls">${esc(s.camera)} · ${kind(s.camera)}</span></div></div>`;
    h += `<div class="verdict"><span class="led-l ${v.led}">${esc(v.label)}</span><b>${esc(v.title)}</b><p>${esc(v.body)}</p></div>`;
    if (v.acts.length) {
      h += '<div class="acts">' + v.acts.map((a) => a.href
        ? `<a class="b" href="${a.href}">${esc(a.text)}</a>`
        : btn(a.id, a.text, a.pri ? "b pri wide" : "b")).join("") + "</div>";
    }
    if (callMode()) {
      const better = has(SETUPS[s.setup].mic) && SETUPS[s.setup].mic !== "AirPods Pro" ? SETUPS[s.setup].mic : "MacBook Pro Microphone";
      h += `<div class="notice"><b>AirPods Pro are in call mode</b><p>${esc(s.liveIn)} turned on their mic, so your voice and everything you hear drop to phone quality.</p>${btn("mic:" + better, "Use " + better)}</div>`;
    }
    h += '<div class="sect"><span>Camera</span><span></span></div>';
    h += `<div class="row"><span class="badge-ico">${ICON.camera}</span><span class="nm">${esc(s.camera)} · ${kind(s.camera)}</span><span class="vl"><span class="pick">⌃</span></span><span class="sb">${s.liveIn ? "● Live in " + esc(s.liveIn) : "Suggested to apps"}</span></div>`;
    h += `<div class="sect"><span>Microphone</span><span>${btn("compare", ui.compare ? "Done" : "Compare", "acc")}</span></div>`;
    if (ui.compare) {
      MICS.filter(has).forEach((m) => {
        const bt = kind(m) === "Bluetooth";
        h += `<div class="row noico${m === s.mic ? " sel" : ""}"><span class="nm">${esc(m)}</span><span class="vl">${m === s.mic ? '<small>In use</small>' : btn("mic:" + m, bt ? "Switch to test" : "Use")}</span><span class="sb">${bt && m !== s.mic ? "Opening it drops AirPods to call quality" : meter(m)}</span></div>`;
      });
    } else {
      h += `<div class="row"><span class="badge-ico">${ICON.mic}</span><span class="nm">${esc(s.mic)} · ${kind(s.mic)}</span><span class="vl">${btn("hear", "Hear Yourself")}</span><span class="sb">${meter(s.mic)}</span></div>`;
    }
    h += '<div class="sect"><span>Speaker</span><span></span></div>';
    const speakerNote = ui.testing ? "♪ Tone in your left ear… then your right" : s.liveIn ? `${esc(s.liveIn)} is using ${esc(s.speaker)}` : "Default output";
    h += `<div class="row"><span class="badge-ico">${ICON.speaker}</span><span class="nm">${esc(s.speaker)} · ${kind(s.speaker)}</span><span class="vl">${btn("test", ui.testing ? "Playing…" : "Test")}</span><span class="sb">${speakerNote}</span></div>`;
    if (missing.length) {
      h += '<div class="sect"><span>Usually here, missing now</span><span></span></div>';
      missing.forEach((d) => {
        h += `<div class="row noico"><span class="nm">${esc(d)}</span><span class="vl"></span><span class="sb">Not plugged in · last seen today 9:02a</span></div>`;
      });
      h += '<p class="ln">Your Mac doesn’t see it on USB at all. Check the cable and hub, or try another port.</p>';
    }
    h += `<div class="disc${ui.record ? " open" : ""}"><button type="button" class="dh" data-act="record" aria-expanded="${ui.record}"><span class="tw" aria-hidden="true">${ICON.chevron}</span><span class="dt"><b>Ready to record?</b></span><span class="dr"><span class="led-l ${toCheck ? "ca" : "go"}">${toCheck ? toCheck + " to check" : "All good"}</span></span></button>`;
    if (ui.record) {
      h += '<div class="db">' + rec.map((r) => `<div class="row noico"><span class="nm"><span class="led-l ${r.ok ? "go" : "ca"}"></span> ${esc(r.name)}</span><span class="sb wrap">${esc(r.text)}</span></div>`).join("") + "</div>";
    }
    h += "</div>";
    if (ui.history) {
      h += '<div class="sect"><span>History</span><span></span></div>';
      h += s.events.slice(0, 6).map((e) => `<p class="ln">${esc(e)}</p>`).join("");
    }
    if (ui.setups) {
      h += '<div class="sect"><span>Setups</span><span></span></div>';
      Object.keys(SETUPS).forEach((name) => {
        const set = SETUPS[name];
        h += `<div class="row noico${name === s.setup ? " sel" : ""}"><span class="nm">${name === s.setup ? "✓ " : ""}${esc(name)}</span><span class="vl">${name === s.setup ? "" : btn("use:" + name, "Use")}</span><span class="sb">${esc(set.mic)} · ${esc(set.speaker)}</span></div>`;
      });
    }
    h += `<div class="pf"><span>${btn("setups", s.setup + " ▾")} ${btn("history", ui.history ? "Hide history" : "History")}</span>${btn("gear", "⚙", "tbi")}</div>`;
    root.className = "pop " + (dark ? "dark" : "light");
    root.innerHTML = h;
    const ready = issues().length === 0; // the menu bar icon warns about device changes, not lighting tips
    menubar.classList.toggle("warn", !ready);
    menubar.setAttribute("aria-label", ready ? "Menu bar icon: ready" : "Menu bar icon: something needs a look");
  }

  function applySetup(name) {
    const set = SETUPS[name];
    s.setup = name;
    if (has(set.mic)) s.mic = set.mic;
    if (has(set.speaker)) s.speaker = set.speaker;
    if (has(set.camera)) s.camera = set.camera;
  }

  const actions = {
    preview: () => say("In the app, this opens the full-screen record preview with guides, a histogram, zebras, and focus peaking. Want to see your own camera? Try the <a href=\"/webcam-test\">free webcam test</a>."),
    hear: () => say("In the app, Hear Yourself records five seconds and plays them back, kept only in memory. This demo doesn’t use your mic; the <a href=\"/mic-test\">free mic test</a> does the same in your browser."),
    test: () => {
      ui.testing = true;
      say("In the app, a tone plays in your left ear, then your right. This demo stays silent; the <a href=\"/speaker-test\">free speaker test</a> plays the real thing.");
      setTimeout(() => { ui.testing = false; render(); }, 2400);
    },
    compare: () => {
      ui.compare = !ui.compare;
      say(ui.compare ? "Compare shows a live level on every mic at once. Talk, and the one hearing you moves. Click one to switch to it." : "Back to the mic in use.");
    },
    record: () => {
      ui.record = !ui.record;
      say(ui.record ? "Ready to record checks the things that ruin a take: camera size, mic quality, disk space, and power. In the app it also runs on its own when Loom, OBS, or QuickTime starts recording." : "Closed Ready to record.");
    },
    history: () => {
      ui.history = !ui.history;
      say(ui.history ? "History lists plug-ins, unplugs, and switches. In the app it stays in one folder on your Mac." : "Closed History.");
    },
    setups: () => {
      ui.setups = !ui.setups;
      say(ui.setups ? "Saved setups. In the app, Green Room picks the one whose devices are plugged in, and Use switches the mic and speakers to it." : "Closed Setups.");
    },
    gear: () => say("The gear menu has Settings, Check for Updates, Send Feedback, and Quit. Settings holds alerts, setups, device names, priority, and ignored apps."),
    keep: () => say("In the app, Keep leaves this device in use and stops warning about it until it disconnects. Nothing changes in this demo, so try the fix button."),
    light: () => {
      s.dark = false;
      note("Light looks good");
      say("Green Room looks at about one frame a second on your Mac and keeps nothing. Once your face is lit, the tip clears.");
    },
    replug: () => {
      s.connected.push(SETUPS[s.setup].mic, SETUPS[s.setup].camera, SETUPS[s.setup].speaker);
      s.connected = [...new Set(s.connected)];
      note(`${SETUPS[s.setup].mic} plugged in`);
      say(`Plugged back in. Your Mac still uses ${s.mic}, so Green Room offers to switch. In the app this happens the moment the device shows up.`);
    },
  };

  root.addEventListener("click", (event) => {
    const el = event.target.closest("[data-act]");
    if (!el) return;
    const [act, arg] = el.dataset.act.split(":");
    if (act === "use") {
      applySetup(arg);
      ui.setups = false;
      note(`Switched to the ${arg} setup`);
      say(`In the app, this makes the ${arg} setup’s mic and speakers your Mac’s defaults, the same as System Settings › Sound.`);
    } else if (act === "switch") {
      const want = SETUPS[s.setup][arg];
      s[arg] = want;
      note(`Switched ${arg === "mic" ? "mic" : "sound"} to ${want}`);
      say(`In the app, this makes ${want} your Mac’s default ${arg === "mic" ? "mic" : "output"}, so Zoom, Meet, and most apps follow.`);
    } else if (act === "mic") {
      s.mic = arg;
      ui.compare = false;
      note(`Switched mic to ${arg}`);
      say(kind(arg) === "Bluetooth" ? "Switched to AirPods Pro. Their mic puts them in call mode, which is why Green Room only tests them once you pick them." : `In the app, this makes ${arg} your Mac’s default mic.`);
    } else if (actions[act]) {
      actions[act]();
    }
    render();
  });

  keys.forEach((k) => k.addEventListener("click", () => {
    start(k.dataset.scenario);
    say(k.dataset.say);
    // On a phone the panel sits below the buttons, so bring it into view.
    if (root.getBoundingClientRect().top > innerHeight * 0.6) root.parentElement.scrollIntoView({ behavior: "smooth", block: "start" });
  }));
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", render);

  // Sample mic levels. Nothing is listening.
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  function levels() {
    root.querySelectorAll("[data-meter]").forEach((m) => {
      const name = m.dataset.meter;
      const loud = name === s.mic ? (name === "AirPods Pro" ? 3 : 5) : name === "MacBook Pro Microphone" ? 2 : 1;
      const n = still ? loud : Math.max(0, Math.min(8, loud + Math.round(Math.random() * 3 - 1.5)));
      m.querySelectorAll("i").forEach((bar, i) => { bar.className = i < n ? (i < 5 ? "g" : "y") : ""; });
    });
  }
  setInterval(levels, still ? 1000 : 140);

  start("airpods");
})();
