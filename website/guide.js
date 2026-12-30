(() => {
  const selector = document.querySelector("#lang");
  const sections = Array.from(document.querySelectorAll("main > section[lang]"));
  const home = document.querySelector("[data-home]");
  const codes = new Map(sections.map(el => [el.lang.split("-")[0], el.lang]));
  const resolve = tag => codes.get(tag.toLowerCase().split(/[-_]/)[0]);
  const preferred = (navigator.languages || [navigator.language]).map(resolve).find(Boolean) || "en";

  function render() {
    const code = resolve(location.hash.slice(1)) || preferred;
    const active = document.getElementById(code);
    for (const section of sections) section.hidden = section !== active;
    selector.value = code;
    selector.setAttribute("aria-label", active.dataset.language);
    selector.title = active.dataset.language + " · " + selector.selectedOptions[0].textContent;
    selector.closest(".language").hidden = false;
    document.documentElement.lang = code;
    document.title = active.querySelector("h1").textContent;
    home.href = "../index.html?lang=" + code;
  }
  selector.addEventListener("change", () => {
    if (location.protocol.startsWith("http")) history.replaceState(null, "", "#" + selector.value);
    else location.hash = selector.value;
    render();
  });
  window.addEventListener("hashchange", render);
  render();
})();
