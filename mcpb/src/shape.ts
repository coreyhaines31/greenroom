// Turns the CLI's JSON into short answers for Claude. Only the listed fields pass through, so nothing the
// CLI might add later reaches the conversation by accident. Device IDs (Core Audio UIDs, camera unique IDs,
// and Bluetooth addresses in history) are dropped: names are what people recognize, and IDs identify hardware.
import { withBugHint } from "./feedback.js";

export const NO_HISTORY = "Nothing yet. Green Room records plug-ins, unplugs, and switches while it's running.";
export const NO_SETUPS = "No setups saved yet. Open Green Room and click Save as my setup.";
export const NO_MIC_TESTS =
  "No mic tests saved yet. The person records one in Green Room: Compare next to the microphone, then Record a " +
  "test. Or they run `greenroom mic-test record` in Terminal.";

const KINDS = new Set(["camera", "microphone", "speaker"]);
const TRANSPORTS = new Set([
  "builtIn", "usb", "bluetooth", "airPlay", "thunderbolt", "display", "continuity", "external", "virtual",
  "aggregate", "other",
]);
const CHANGES = new Set(["connected", "disconnected", "selected"]);
const LEVEL_MEASURES = new Set(["loudness", "speech"]);
const MAX_TEXT = 300;
const MAX_ITEMS = 100;
// A test is a few hundred characters per mic, so a list shows the newest ones and says how many it left out.
const MAX_TESTS = 20;
const MAX_CLIPS = 16;
const MAX_PATH = 1024;

type Shaped = { ok: boolean; text: string };
type Item = Record<string, unknown>;

function parse(stdout: string): unknown {
  try {
    return JSON.parse(stdout);
  } catch {
    return undefined;
  }
}

function items(value: unknown): Item[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is Item => Boolean(item) && typeof item === "object").slice(0, MAX_ITEMS);
}

function text(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value.slice(0, MAX_TEXT) : undefined;
}

function texts(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.map(text).filter((item): item is string => item !== undefined).slice(0, MAX_ITEMS);
}

function oneOf(value: unknown, allowed: Set<string>): string | undefined {
  return typeof value === "string" && allowed.has(value) ? value : undefined;
}

// Seconds between 1970 and 2001, the epoch of Swift's default date encoding.
const SWIFT_EPOCH = 978_307_200;

// "2026-10-29T18:14:09Z" -> "2026-10-29T18:14Z": seconds don't matter here. `status --recording` encodes dates
// with Swift's default strategy (seconds since 2001) instead of ISO 8601, so numbers are converted too.
function minute(value: unknown): string | undefined {
  if (typeof value === "number" && Number.isFinite(value) && value > 0 && value < 4e9) {
    value = new Date((value + SWIFT_EPOCH) * 1000).toISOString();
  }
  if (typeof value !== "string") return undefined;
  const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?Z$/.exec(value);
  return match ? `${match[1]}Z` : undefined;
}

// Drops undefined fields so the JSON stays short.
function compact(object: Item): Item {
  return Object.fromEntries(Object.entries(object).filter(([, value]) => value !== undefined));
}

const unreadable = (what: string): Shaped => ({ ok: false, text: withBugHint(`Couldn't read Green Room's ${what}.`) });

export function shapeStatus(stdout: string, code: 0 | 2): Shaped {
  const parsed = parse(stdout);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return unreadable("status");
  const report = parsed as Item;

  const inUse = items(report.inUse).map((device) => {
    const live = texts(device.liveIn);
    return compact({
      kind: oneOf(device.kind, KINDS),
      name: text(device.name),
      transport: oneOf(device.transport, TRANSPORTS),
      live_in: live.length ? live : undefined,
    });
  });
  const problems = items(report.problems).map((problem) => {
    const message = text(problem.message);
    const advice = text(problem.advice);
    return compact({
      kind: oneOf(problem.kind, KINDS),
      device: text(problem.device),
      message,
      advice: advice === message ? undefined : advice,
      last_seen: minute(problem.lastSeen),
    });
  });
  const missing = texts(report.missing);
  const flaky = texts(report.flaky);

  const answer: Item = compact({
    problem: code === 2,
    ready: report.ready === true,
    setup: text(report.setup),
    in_use: inUse,
    problems,
    missing: missing.length ? missing : undefined,
    flaky: flaky.length ? flaky : undefined,
  });
  if (report.recording && typeof report.recording === "object") {
    const checks = items((report.recording as Item).items).map((item) =>
      compact({ title: text(item.title), detail: text(item.detail), passed: item.passed === true }),
    );
    answer.recording = { ready: checks.every((check) => check.passed === true), checks };
  }
  return { ok: true, text: JSON.stringify(answer) };
}

export function shapeDevices(stdout: string): Shaped {
  const parsed = parse(stdout);
  if (!Array.isArray(parsed)) return unreadable("device list");

  const connected: Record<string, Item[]> = { camera: [], microphone: [], speaker: [] };
  const notConnected: Item[] = [];
  for (const device of items(parsed)) {
    const kind = oneOf(device.kind, KINDS);
    const name = text(device.name);
    if (!kind || !name) continue;
    const transport = oneOf(device.transport, TRANSPORTS);
    if (device.connected === true) {
      connected[kind].push(compact({ name, transport, in_use: device.inUse === true ? true : undefined }));
    } else {
      notConnected.push(compact({
        kind, name, transport, reason: text(device.reason), advice: text(device.advice),
        last_seen: minute(device.lastSeen),
      }));
    }
  }
  const answer: Item = {
    cameras: connected.camera,
    microphones: connected.microphone,
    speakers: connected.speaker,
  };
  if (notConnected.length) answer.not_connected = notConnected;
  return { ok: true, text: JSON.stringify(answer) };
}

export function shapeHistory(stdout: string, limit: number): Shaped {
  const parsed = parse(stdout);
  if (!Array.isArray(parsed)) return unreadable("history");

  const events = items(parsed)
    .map((event) => {
      const device = event.device && typeof event.device === "object" ? (event.device as Item) : {};
      return compact({
        time: minute(event.time),
        change: oneOf(event.change, CHANGES),
        kind: oneOf(device.kind, KINDS),
        name: text(device.name),
        transport: oneOf(device.transport, TRANSPORTS),
      });
    })
    .filter((event) => event.time && event.change && event.name)
    .slice(0, limit);
  const answer: Item = { events };
  if (events.length === 0) answer.note = NO_HISTORY;
  return { ok: true, text: JSON.stringify(answer) };
}

export function shapeSetups(stdout: string): Shaped {
  const parsed = parse(stdout);
  if (!Array.isArray(parsed)) return unreadable("setups");

  const setups = items(parsed)
    .map((setup) => {
      const devices = setup.devices && typeof setup.devices === "object" ? (setup.devices as Item) : {};
      return compact({
        name: text(setup.name),
        fits: setup.fits === true,
        connected: Number.isInteger(setup.connected) ? setup.connected : undefined,
        camera: text(devices.camera),
        microphone: text(devices.microphone),
        speaker: text(devices.speaker),
      });
    })
    .filter((setup) => setup.name);
  const answer: Item = { setups };
  if (setups.length === 0) answer.note = NO_SETUPS;
  return { ok: true, text: JSON.stringify(answer) };
}

// One decimal is finer than anyone hears, and keeps a table of mics short.
function tenths(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? Math.round(value * 10) / 10 : undefined;
}

function count(value: unknown): number | undefined {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 ? value : undefined;
}

// A full path with no way back up the tree. Paths show where the person keeps their files, so only the test's
// own folder and the files inside it pass.
function path(value: unknown): string | undefined {
  if (typeof value !== "string" || !value.startsWith("/") || value.length > MAX_PATH) return undefined;
  return /[\0\n\r]/.test(value) || value.split("/").includes("..") ? undefined : value;
}

function fileIn(folder: string | undefined, value: unknown, extension: string): string | undefined {
  const file = path(value);
  if (!folder || !file || !file.endsWith(extension)) return undefined;
  const name = file.slice(folder.length + 1);
  return file.startsWith(`${folder}/`) && name.length > extension.length && !name.includes("/") ? file : undefined;
}

function micTest(test: Item): Item {
  const folder = path(test.folder);
  const session = text(test.session);
  if (test.readable !== true) return compact({ session, folder, unreadable: true });

  const levelMatch = test.levelMatch && typeof test.levelMatch === "object" ? (test.levelMatch as Item) : {};
  const clips = items(test.clips).slice(0, MAX_CLIPS).map((clip) => {
    const metrics = clip.metrics && typeof clip.metrics === "object" ? (clip.metrics as Item) : {};
    const balance = clip.balance && typeof clip.balance === "object" ? (clip.balance as Item) : {};
    return compact({
      name: text(clip.name),
      transport: oneOf(clip.transport, TRANSPORTS),
      native_sample_rate: count(clip.nativeSampleRate),
      take: count(clip.take),
      file: fileIn(folder, clip.file, ".wav"),
      matched_file: fileIn(folder, clip.matchedFile, ".wav"),
      match_gain_db: tenths(clip.matchGainDB),
      speech_dbfs: tenths(metrics.speechDBFS),
      noise_floor_dbfs: tenths(metrics.noiseFloorDBFS),
      snr_db: tenths(metrics.snrDB),
      loudness_lufs: tenths(metrics.loudnessLUFS),
      true_peak_dbfs: tenths(metrics.truePeakDBFS),
      clipped_samples: count(metrics.clippedSamples),
      low_db: tenths(balance.lowDB),
      mid_db: tenths(balance.midDB),
      high_db: tenths(balance.highDB),
      sibilance_db: tenths(balance.sibilanceDB),
    });
  }).filter((clip) => clip.name);
  const notRecorded = items(test.failures)
    .map((failure) => compact({ name: text(failure.name), reason: text(failure.reason) }))
    .filter((failure) => failure.name);

  return compact({
    session,
    recorded_at: minute(test.recordedAt),
    seconds: tenths(test.seconds),
    same_take: typeof test.simultaneous === "boolean" ? test.simultaneous : undefined,
    sample_rate: count(test.sampleRate),
    matched_by: oneOf(levelMatch.measure, LEVEL_MEASURES),
    matched_to: tenths(levelMatch.target),
    folder,
    prompt_file: fileIn(folder, test.prompt, ".md"),
    clips,
    not_recorded: notRecorded.length ? notRecorded : undefined,
  });
}

// `mic-test list` prints an array of tests, newest first; `mic-test show` prints one.
export function shapeMicTests(stdout: string): Shaped {
  const parsed = parse(stdout);
  if (!parsed || typeof parsed !== "object") return unreadable("mic tests");

  const all = Array.isArray(parsed) ? parsed.filter((item) => Boolean(item) && typeof item === "object") : [parsed];
  const tests = (all as Item[]).slice(0, MAX_TESTS).map(micTest).filter((test) => test.session);
  const answer: Item = { tests };
  if (all.length === 0) answer.note = NO_MIC_TESTS;
  else if (all.length > MAX_TESTS) {
    answer.note = `These are the ${MAX_TESTS} newest of ${all.length} saved tests. The rest are older.`;
  }
  return { ok: true, text: JSON.stringify(answer) };
}
