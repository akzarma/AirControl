// Store only a local count and a cooldown. Count acknowledged interactions,
// never status polls, frames of a swipe, or intermediate slider samples.
export function installGuide(eligible, canShow, present) {
  const key = "aircontrol.install.v1",
    session = "aircontrol.install.visit";
  let count = 0,
    paused = !eligible,
    ready = false,
    timer;
  const touching = new Set();
  try {
    const pref = JSON.parse(localStorage.getItem(key)) || {};
    count = Math.min(7, Number(pref.uses) || 0);
    paused ||= pref.never || Date.now() < pref.after || !!sessionStorage.getItem(session);
  } catch {
    paused = true;
  }
  function shown(never = false) {
    paused = true;
    ready = false;
    clearTimeout(timer);
    try {
      const pref = JSON.parse(localStorage.getItem(key)) || {};
      localStorage.setItem(
        key,
        JSON.stringify({ never: never || !!pref.never, after: Date.now() + 7 * 86400000, uses: 0 }),
      );
      sessionStorage.setItem(session, "1");
    } catch {}
  }
  function schedule() {
    clearTimeout(timer);
    if (paused || !ready || document.hidden || touching.size) return;
    timer = setTimeout(() => {
      if (paused || !ready || document.hidden || touching.size || !canShow()) return;
      shown();
      present();
    }, 2800);
  }
  function used() {
    if (paused || document.hidden) return;
    if (!ready) {
      count = Math.min(7, count + 1);
      try {
        localStorage.setItem(key, JSON.stringify({ uses: count }));
      } catch {
        paused = true;
        return;
      }
      ready = count === 7;
    }
    schedule();
  }
  if (!paused) {
    document.addEventListener(
      "pointerdown",
      (event) => {
        touching.add(event.pointerId);
        clearTimeout(timer);
      },
      true,
    );
    for (const type of ["pointerup", "pointercancel"]) {
      document.addEventListener(
        type,
        (event) => {
          touching.delete(event.pointerId);
          schedule();
        },
        true,
      );
    }
    document.addEventListener("keydown", schedule, true);
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) {
        clearTimeout(timer);
        touching.clear();
        ready = false;
      }
    });
  }
  function mount(box) {
    shown();
    const demo = document.createElement("div");
    demo.className = "installGuide";
    demo.innerHTML =
      '<div class="demo" aria-hidden="true">' +
      '<div class="demoFrame safari"><img alt=""><b>AirControl</b>' +
      '<div class="address"><svg><use href="#i-mac"/></svg>AirControl<svg><use href="#i-share"/></svg><i></i></div></div>' +
      '<div class="demoFrame share"><div class="demoBrand"><img alt="">AirControl</div>' +
      '<div class="demoOption">Add to Home Screen <svg><use href="#i-add"/></svg><i></i></div></div>' +
      '<div class="demoFrame add"><div class="demoNav"><span>Cancel</span><b>Home Screen</b><em>Add<i></i></em></div>' +
      '<div class="demoBrand"><img alt="">AirControl</div><div class="demoOption">Open as Web App <span class="demoSwitch"></span></div></div>' +
      "</div>" +
      "<ol><li>In Safari, tap <b>Share</b>. It may be under <b>More</b>.</li>" +
      "<li>Choose <b>Add to Home Screen</b>. Tap <b>View More</b> if needed.</li>" +
      "<li>Turn on <b>Open as Web App</b> and tap <b>Add</b>.</li></ol>" +
      "<p>Enter a fresh code from your Mac if the app asks you to pair again.</p>" +
      '<button class="primary" data-dismiss="yes">Got It</button>' +
      '<button id="noInstall" data-dismiss="yes">Do not show me again</button>';
    demo.querySelector("#noInstall").onclick = () => shown(true);
    for (const img of demo.querySelectorAll("img"))
      img.src = document.querySelector('link[rel="apple-touch-icon"]').href;
    box.append(demo);
  }
  return { used, schedule, mount };
}
