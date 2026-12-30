(() => {
  const byId = id => document.getElementById(id);
  const stage = document.querySelector(".stage");
  const buttons = document.querySelectorAll("[data-scene]");
  const labels = Array.from(document.querySelectorAll("[data-i18n]"), el => [el, el.textContent]);
  const controls = Array.from(document.querySelectorAll("[data-i18n-label]"), el => [el, el.getAttribute("aria-label")]);
  const selector = byId("lang");
  const languageLinks = document.querySelectorAll('a[href^="privacy/"], a[href^="testing/"]');
  const menu = document.querySelector(".nav-toggle");
  const sections = byId("sections");
  function expandMenu(open) {
    menu.setAttribute("aria-expanded", String(open));
    sections.classList.toggle("open", open);
  }
  // CSS switches links and menu together, even during live resizing.
  menu.hidden = false;
  matchMedia("(max-width: 990px)").addEventListener("change", () => expandMenu(false));
  menu.addEventListener("click", () => {
    const open = !sections.classList.contains("open");
    expandMenu(open);
    if (open) sections.querySelector("a").focus({preventScroll:true});
  });
  document.addEventListener("click", event => {
    if (!menu.contains(event.target)) expandMenu(false);
  });
  document.addEventListener("focusin", event => {
    if (!menu.contains(event.target) && !sections.contains(event.target)) expandMenu(false);
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && sections.classList.contains("open")) {
      expandMenu(false);
      menu.focus();
    }
  });
  const locales = typeof bridgeyLocales === "undefined" ? {} : bridgeyLocales;
  const requested = new URLSearchParams(location.search).get("lang");
  const preferences = requested ? [requested] : (navigator.languages || [navigator.language]);
  function supportedLocale(tag) {
    const base = tag.toLowerCase().split(/[-_]/)[0];
    const code = base === "pt" ? "pt-BR" : base;
    return code === "en" || Object.hasOwn(locales, code) ? code : null;
  }
  let language = preferences.map(supportedLocale).find(Boolean) || "en";
  let current = "text";
  let playing = false;
  let timer;

  const t = source => locales[language]?.[source] ?? source;
  function element(tag, label) {
    const node = document.createElement(tag);
    if (label) node.textContent = label;
    return node;
  }

  function photo() {
    const img = element("img");
    img.src = "assets/bay.svg";
    img.alt = t("Sunset over the bay");
    return img;
  }

  function example() {
    const mia = t("Mia");
    const address = t("12 Park Lane");
    const action = playing ? t("Pause") : t("Play");
    switch (current) {
      case "text":
        return {
          title: t("Copy on Android."), subtitle: t("Paste on Mac."),
          lead: t("Send a café address straight to your notes, without messaging yourself."),
          name: mia, origin: [t("Meet here at 11?"), element("br"), element("mark", address)],
          send: t("Send to Mac"), app: t("Notes"),
          destination: [element("strong", t("Saturday brunch")), element("span", address)],
          result: t("Address pasted into Notes")
        };
      case "photo":
        return {
          title: t("From your gallery."), subtitle: t("Into Finder."),
          lead: t("Share a photo with Bridgey on Android and open the file on your Mac."),
          name: t("Gallery"), origin: [photo()], send: t("Share"),
          app: "Finder · Bay.svg", destination: [photo()],
          result: t("File received on Mac")
        };
      case "chat":
        return {
          title: t("Phone in your bag?"), subtitle: t("Reply on Mac."),
          lead: t("Reply from your keyboard when the Android notification offers a reply action."),
          name: mia, origin: [t("Coffee at 11?")], send: t("Show on Mac"),
          app: "Bridgey · " + mia,
          destination: [element("strong", t("Coffee at 11?")), element("span", t("You · See you there!"))],
          result: t("Reply sent through Android")
        };
      case "call":
        return {
          title: t("See who’s calling."), subtitle: t("Answer on Mac."),
          lead: t("Accept the call on your Mac. Talk on your phone or its connected headset."),
          name: t("Phone"), origin: [t("Incoming call")], send: t("Show on Mac"),
          app: "Bridgey", destination: [element("strong", t("Incoming call")), element("span", t("Answer  ·  Decline"))],
          result: t("Call controls on Mac")
        };
      case "music": {
        const bars = element("div");
        bars.className = "equalizer";
        bars.dataset.playing = String(playing);
        bars.setAttribute("aria-hidden", "true");
        for (let i = 0; i < 13; i++) bars.append(element("i"));
        return {
          title: t("Music on Mac."), subtitle: t("Remote on Android."),
          lead: t("Choose a player on Mac. Try the phone button in this silent demo."),
          name: "Music", origin: [element("b", "Blue Bay"), element("br"), "June"], send: action, app: "Music",
          destination: [element("strong", "Blue Bay"), bars],
          result: playing ? t("0.6 · Playing on Mac") : t("0.6 · Paused on Mac")
        };
      }
    }
  }

  function render(animate) {
    clearTimeout(timer);
    stage.classList.remove("moving", "arrived");
    stage.dataset.demo = current;
    for (const button of buttons) button.setAttribute("aria-pressed", String(button.dataset.scene === current));
    const scene = example();
    byId("line1").textContent = scene.title;
    byId("line2").textContent = scene.subtitle;
    byId("lead").textContent = scene.lead;
    byId("name").textContent = scene.name;
    document.querySelector(".avatar").textContent = scene.name[0];
    byId("origin").replaceChildren(...scene.origin);
    byId("send").textContent = scene.send;
    byId("appName").textContent = scene.app;
    const finish = () => {
      stage.classList.remove("moving");
      if (animate) stage.classList.add("arrived");
      byId("destination").replaceChildren(...scene.destination);
      byId("result").textContent = t("Demo · ") + scene.result;
    };
    if (!animate || matchMedia("(prefers-reduced-motion: reduce)").matches) {
      finish();
      return;
    }
    byId("destination").replaceChildren(element("span", "…"));
    byId("result").textContent = t("Demo · Sending…");
    void stage.offsetWidth;
    stage.classList.add("moving");
    timer = setTimeout(finish, 860);
  }

  function localize() {
    document.documentElement.lang = language;
    selector.value = language;
    document.title = t("Bridgey — Connect Android and Mac over Wi-Fi");
    selector.setAttribute("aria-label", t("Language"));
    selector.title = t("Language") + " · " + selector.selectedOptions[0].textContent;
    document.querySelector(".scenarios").setAttribute("aria-label", t("Examples"));
    for (const [el, en] of labels) el.textContent = t(en);
    for (const [el, en] of controls) el.setAttribute("aria-label", t(en));
    for (const link of languageLinks) {
      link.hash = language;
    }
    document.dispatchEvent(new Event("bridgey:language"));
  }

  for (const button of buttons) button.addEventListener("click", () => {
    current = button.dataset.scene;
    playing = current === "music";
    render(true);
  });
  byId("send").addEventListener("click", () => {
    if (current === "music") playing = !playing;
    render(true);
  });
  byId("replay").addEventListener("click", () => render(true));
  selector.addEventListener("change", () => {
    language = supportedLocale(selector.value) || "en";
    localize();
    render(false);
    if (location.protocol.startsWith("http")) {
      const url = new URL(location.href);
      url.searchParams.set("lang", document.documentElement.lang);
      history.replaceState(null, "", url);
    }
  });
  localize();
  render(true);
})();
