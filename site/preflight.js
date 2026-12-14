// The checks are simulated even when the visitor previews their own camera.
const panel = document.getElementById("preflight");
const button = panel.querySelector(".acts button");
const theme = matchMedia("(prefers-color-scheme: dark)");
function updateTheme() {
  panel.classList.toggle("dark", theme.matches);
  panel.classList.toggle("light", !theme.matches);
}
updateTheme();
theme.addEventListener("change", updateTheme);

button.hidden = false;
button.addEventListener("click", () => {
  const ready = panel.classList.toggle("ready");
  panel.querySelectorAll(".mic .led-l, .verdict .led-l").forEach((led) => {
    led.classList.toggle("go", ready);
    led.classList.toggle("ca", !ready);
  });
  panel.querySelector(".mic .sb").textContent = ready ? "Shure MV7" : "AirPods Pro";
  panel.querySelector(".mic .led-l").textContent = ready ? "Ready" : "Wrong mic";
  panel.querySelector(".verdict .led-l").textContent = ready ? "3 of 3 ready" : "2 of 3 ready";
  panel.querySelector(".verdict b").textContent = ready ? "Ready for your call" : "AirPods took over your mic";
  panel.querySelector(".verdict p").textContent = ready ? "Shure MV7 is back. All three match your setup." : "Your Studio setup uses the Shure MV7.";
  button.textContent = ready ? "Replay example" : "Switch to Shure MV7";
});

const toggle = panel.querySelector("#camera-toggle");
const video = panel.querySelector("video");
const note = panel.querySelector("#camera-note");
const camera = panel.querySelector(".camera .sb");
const defaultNote = note.textContent;
const sampleCamera = camera.textContent;
let activeRequest;

function stopPreview(message = defaultNote) {
  activeRequest = null;
  video.srcObject?.getTracks().forEach(track => track.stop());
  video.srcObject = null;
  video.hidden = true;
  toggle.textContent = "Use my camera";
  camera.textContent = sampleCamera;
  note.textContent = message;
}

if (navigator.mediaDevices?.getUserMedia) {
  toggle.hidden = false;
  toggle.addEventListener("click", async () => {
    if (activeRequest) return stopPreview();
    const request = navigator.mediaDevices.getUserMedia({ video: { facingMode: "user" }, audio: false });
    activeRequest = request;
    toggle.textContent = "Cancel";
    note.textContent = "Allow camera access in your browser to preview.";
    try {
      const stream = await request;
      // Permission can arrive after cancellation, navigation or a tab switch.
      if (activeRequest !== request) {
        stream.getTracks().forEach(track => track.stop());
        return;
      }
      video.srcObject = stream;
      stream.getVideoTracks()[0].onended = () => stopPreview("Camera disconnected. Showing the example.");
      video.hidden = false;
      await video.play();
      if (activeRequest !== request) return;
      toggle.textContent = "Stop camera";
      camera.textContent = "Your camera · Live";
      note.textContent = "Live on this device · Mic and speakers simulated";
    } catch (error) {
      if (activeRequest !== request) return;
      stopPreview(error.name === "NotAllowedError"
        ? "Camera blocked. Allow access in site settings or use the example."
        : "Camera unavailable. Check your camera or use the example.");
    }
  });
  window.addEventListener("pagehide", () => stopPreview());
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) stopPreview();
  });
} else {
  note.textContent = "Camera preview unavailable · Showing sample devices";
}
