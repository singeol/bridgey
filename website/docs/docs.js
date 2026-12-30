(() => {
  const search = document.querySelector(".search");
  const input = document.getElementById("doc-search");
  const status = document.getElementById("search-status");
  const empty = document.getElementById("no-results");
  const sections = [...document.querySelectorAll(".docs-content section")];
  const links = [...document.querySelectorAll('.docs-sidebar a[href^="#"]')];
  const normalize = value => value.toLowerCase().replace(/[-‑\s]/g, "");
  const index = sections.map(section => normalize(section.textContent));
  const jump = document.getElementById("doc-jump");
  for (const link of links) jump.add(new Option(link.textContent, link.hash));
  jump.addEventListener("change", () => {
    reset();
    if (jump.value) {
      location.hash = jump.value;
      document.getElementById(jump.value.slice(1)).scrollIntoView();
    }
    jump.value = "";
  });
  const initiallyOpen = new Set(document.querySelectorAll("details[open]"));

  function filter() {
    const term = normalize(input.value);
    let count = 0;
    sections.forEach((section, i) => {
      section.hidden = !index[i].includes(term);
      if (!section.hidden) count++;
    });
    for (const detail of document.querySelectorAll("details")) {
      detail.open = term ? normalize(detail.textContent).includes(term) : initiallyOpen.has(detail);
    }
    empty.hidden = count > 0;
    status.textContent = term ? count + (count === 1 ? " topic" : " topics") : "";
  }

  function reset() {
    if (!input.value) return;
    input.value = "";
    filter();
  }

  function highlight() {
    const current = sections.filter(section => !section.hidden && section.getBoundingClientRect().top <= 130).pop();
    for (const link of links) {
      if (current && link.hash === "#" + current.id) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    }
  }

  input.addEventListener("input", () => {
    filter();
    window.scrollTo({top: 0, behavior: "instant"});
    highlight();
  });
  document.addEventListener("click", event => {
    if (event.target.closest('a[href^="#"]')) reset();
  });
  window.addEventListener("hashchange", () => {
    if (input.value) {
      reset();
      document.getElementById(location.hash.slice(1))?.scrollIntoView();
    }
  });
  window.addEventListener("scroll", highlight, {passive: true});
  search.hidden = false;
  document.querySelector(".docs-sidebar").classList.add("ready");
  highlight();
})();
