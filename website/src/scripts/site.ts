// Page motion: scroll reveals, the scene players (components/Stage.astro) and the one-shot sequences in the
// AI panels. All of it is decoration on top of content that is already visible without JavaScript.
const reduce = matchMedia("(prefers-reduced-motion: reduce)");

function reveals() {
  const items = document.querySelectorAll<HTMLElement>("[data-reveal], [data-seq]");
  if (!items.length || !("IntersectionObserver" in window)) return;
  document.documentElement.classList.add("reveal");
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      e.target.classList.add("is-in");
      io.unobserve(e.target);
    }
  }, { rootMargin: "0px 0px -8% 0px", threshold: 0.12 });
  items.forEach((el) => io.observe(el));
}

function stage(el: HTMLElement) {
  const tabs = [...el.querySelectorAll<HTMLButtonElement>('[role="tab"]')];
  const scenes = [...el.querySelectorAll<HTMLElement>(".scene")];
  const captions = [...el.querySelectorAll<HTMLElement>(".caption")];
  const play = el.querySelector<HTMLButtonElement>(".play");
  if (tabs.length < 2 || !play) return;
  el.classList.add("is-live");
  let index = 0;
  let stopped = reduce.matches; // the visitor paused it, picked a tab, or prefers less motion
  let visible = false;
  let held = false; // pointer or keyboard focus inside

  const sync = () => {
    const playing = !stopped;
    el.classList.toggle("is-playing", playing);
    el.classList.toggle("is-paused", playing && (!visible || held || document.hidden));
    el.classList.toggle("is-stopped", !playing);
    play.setAttribute("aria-label", (playing ? play.dataset.pause : play.dataset.play) || "");
  };
  const show = (next: number, focus = false) => {
    index = (next + tabs.length) % tabs.length;
    tabs.forEach((t, i) => {
      t.setAttribute("aria-selected", String(i === index));
      t.tabIndex = i === index ? 0 : -1;
      // Restart the progress bar on the newly selected tab.
      const bar = t.querySelector<HTMLElement>(".tab-bar");
      if (bar && i === index) { bar.style.animation = "none"; void bar.offsetWidth; bar.style.animation = ""; }
    });
    scenes.forEach((s, i) => s.classList.toggle("is-active", i === index));
    captions.forEach((c, i) => c.classList.toggle("is-active", i === index));
    if (focus) tabs[index].focus();
  };

  el.addEventListener("animationend", (e) => {
    if ((e.target as HTMLElement).classList.contains("tab-bar") && !stopped) show(index + 1);
  });
  tabs.forEach((t, i) => t.addEventListener("click", () => { stopped = true; show(i); sync(); }));
  el.querySelector('[role="tablist"]')?.addEventListener("keydown", (e) => {
    const k = (e as KeyboardEvent).key;
    const step = k === "ArrowRight" ? 1 : k === "ArrowLeft" ? -1 : 0;
    if (!step && k !== "Home" && k !== "End") return;
    e.preventDefault();
    stopped = true;
    show(k === "Home" ? 0 : k === "End" ? tabs.length - 1 : index + step, true);
    sync();
  });
  play.addEventListener("click", () => { stopped = !stopped; if (!stopped) show(index); sync(); });
  el.addEventListener("pointerenter", () => { held = true; sync(); });
  el.addEventListener("pointerleave", () => { held = false; sync(); });
  el.addEventListener("focusin", () => { held = true; sync(); });
  el.addEventListener("focusout", (e) => { if (!el.contains(e.relatedTarget as Node)) { held = false; sync(); } });
  document.addEventListener("visibilitychange", sync);
  reduce.addEventListener?.("change", () => { if (reduce.matches) { stopped = true; sync(); } });
  new IntersectionObserver(([e]) => { visible = e.isIntersecting; sync(); }, { threshold: 0.35 }).observe(el);
  sync();
}

// The header's language list and phone menu are <details>: Escape or a click elsewhere closes them, and
// opening one closes the other.
function popovers() {
  const all = [...document.querySelectorAll<HTMLDetailsElement>(".site-header details")];
  all.forEach((d) => d.addEventListener("toggle", () => { if (d.open) all.forEach((o) => { if (o !== d) o.open = false; }); }));
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Escape") return;
    const open = all.find((d) => d.open);
    if (!open) return;
    open.open = false;
    open.querySelector("summary")?.focus();
  });
  document.addEventListener("click", (e) => all.forEach((d) => { if (d.open && !d.contains(e.target as Node)) d.open = false; }));
}

popovers();

reveals();
document.querySelectorAll<HTMLElement>("[data-stage]").forEach(stage);
