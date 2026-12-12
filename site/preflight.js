// A sample setup only. The full panel and other scenarios live on /demo.
const panel = document.getElementById("preflight");
const button = panel.querySelector("button");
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
