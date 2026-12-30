(() => {
  const byId = id => document.getElementById(id);
  const links = Array.from(document.querySelectorAll("[data-shot]"));
  const modes = document.querySelectorAll("[data-mode]");
  const strip = byId("shots");
  const viewer = byId("viewer");
  let selected = 0;
  let theme = "dark";
  const previews = document.querySelectorAll("[data-preview]");
  const panels = document.querySelectorAll("[data-panel]");
  let preview = "01-music";

  function setTheme(mode) {
    theme = mode;
    const language = document.documentElement.lang;
    const folder = "assets/screens/" + (language === "en" ? "" : language + "/");
    const path = name => folder + name + "-" + mode + ".png";
    for (const button of modes) {
      button.setAttribute("aria-pressed", String(button.dataset.mode === mode));
    }
    for (const link of links) {
      link.href = path(link.dataset.shot);
      link.querySelector("img").src = link.href;
    }
    byId("handset").src = path(preview);
  }

  for (const button of previews) {
    button.addEventListener("click", () => {
      preview = button.dataset.preview;
      for (const tab of previews) tab.setAttribute("aria-pressed", String(tab === button));
      for (const panel of panels) panel.hidden = panel.dataset.panel !== preview;
      byId("handset").src = links.find(link => link.dataset.shot === preview).href;
    });
  }
  document.querySelector(".modes").hidden = false;

  function show(index) {
    selected = (index + links.length) % links.length;
    const link = links[selected];
    const title = byId(link.getAttribute("aria-labelledby")).textContent;
    byId("shotTitle").textContent = title;
    byId("fullShot").alt = title;
    byId("fullShot").src = link.href;
    byId("openShot").href = link.href;
    if (!viewer.open) viewer.showModal();
  }

  function arrows() {
    byId("previousShot").disabled = strip.scrollLeft <= 1;
    byId("nextShot").disabled = strip.scrollLeft + strip.clientWidth >= strip.scrollWidth - 1;
  }

  function slide(direction) {
    const distance = links[1].getBoundingClientRect().left - links[0].getBoundingClientRect().left;
    strip.scrollBy({
      left: direction * distance,
      behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth"
    });
  }

  document.addEventListener("bridgey:language", () => {
    setTheme(theme);
    if (viewer.open) show(selected);
  });
  setTheme(theme);
  for (const button of modes) button.addEventListener("click", () => setTheme(button.dataset.mode));
  byId("previousShot").addEventListener("click", () => slide(-1));
  byId("nextShot").addEventListener("click", () => slide(1));
  strip.addEventListener("scroll", arrows, {passive: true});
  window.addEventListener("resize", arrows);
  arrows();

  if (typeof viewer.showModal !== "function") return;
  links.forEach((link, index) => link.addEventListener("click", event => {
    if (event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    show(index);
  }));
  byId("backShot").addEventListener("click", () => show(selected - 1));
  byId("forwardShot").addEventListener("click", () => show(selected + 1));
  byId("closeShot").addEventListener("click", () => viewer.close());
  viewer.addEventListener("click", event => {
    if (event.target !== viewer) return;
    const rect = viewer.getBoundingClientRect();
    if (event.clientX < rect.left || event.clientX > rect.right ||
        event.clientY < rect.top || event.clientY > rect.bottom) viewer.close();
  });
  viewer.addEventListener("keydown", event => {
    if (event.key === "ArrowLeft") show(selected - 1);
    if (event.key === "ArrowRight") show(selected + 1);
  });
})();
