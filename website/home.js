(() => {
  const byId = id => document.getElementById(id);
  const stage = document.querySelector(".stage");
  const buttons = document.querySelectorAll("[data-scene]");
  const labels = Array.from(document.querySelectorAll("[data-ru]"), el => [el, el.textContent]);
  const controls = Array.from(document.querySelectorAll("[data-label-ru]"), el => [el, el.getAttribute("aria-label")]);
  const language = new URLSearchParams(location.search).get("lang") || navigator.language;
  let ru = /^ru($|-)/i.test(language);
  let current = "text";
  let playing = false;
  let timer;

  const t = (en, russian) => ru ? russian : en;
  function element(tag, label) {
    const node = document.createElement(tag);
    if (label) node.textContent = label;
    return node;
  }

  function photo() {
    const img = element("img");
    img.src = "assets/bay.svg";
    img.alt = t("Sunset over the bay", "Закат над заливом");
    return img;
  }

  function example() {
    const mia = t("Mia", "Мия");
    const address = t("12 Park Lane", "Парк, вход 2");
    const action = playing ? t("Pause", "Пауза") : t("Play", "Включить");
    switch (current) {
      case "text":
        return {
          title: t("Copy on Android.", "Текст с Android."), subtitle: t("Paste on Mac.", "В заметки на Mac."),
          lead: t("Send a café address straight to your notes, without messaging yourself.",
                  "Вставьте адрес в заметку, не пересылая его себе в чат."),
          name: mia, origin: [t("Meet here at 11?", "В 11 здесь?"), element("br"), element("mark", address)],
          send: t("Send to Mac", "На Mac"), app: t("Notes", "Заметки"),
          destination: [element("strong", t("Saturday brunch", "Встреча в субботу")), element("span", address)],
          result: t("Address pasted into Notes", "Место встречи в заметке")
        };
      case "photo":
        return {
          title: t("From your gallery.", "Из галереи."), subtitle: t("Into Finder.", "Прямо в Finder."),
          lead: t("Share a photo with Bridgey on Android and open the file on your Mac.",
                  "Выберите Bridgey в меню «Поделиться» на телефоне и откройте фото на Mac."),
          name: t("Gallery", "Фото"), origin: [photo()], send: t("Share", "Поделиться"),
          app: "Finder · Bay.svg", destination: [photo()],
          result: t("File received on Mac", "Файл получен на Mac")
        };
      case "chat":
        return {
          title: t("Phone in your bag?", "Телефон в сумке?"), subtitle: t("Reply on Mac.", "Ответьте с Mac."),
          lead: t("Reply from your keyboard when the Android notification offers a reply action.",
                  "Печатайте на клавиатуре Mac, если в уведомлении Android доступен быстрый ответ."),
          name: mia, origin: [t("Coffee at 11?", "Кофе в 11?")], send: t("Show on Mac", "На Mac"),
          app: "Bridgey · " + mia,
          destination: [element("strong", t("Coffee at 11?", "Кофе в 11?")), element("span", t("You · See you there!", "Вы · До встречи!"))],
          result: t("Reply sent through Android", "Ответ отправлен через Android")
        };
      case "call":
        return {
          title: t("See who’s calling.", "Звонок на Android."), subtitle: t("Answer on Mac.", "Примите с Mac."),
          lead: t("Accept the call on your Mac. Talk on your phone or its connected headset.",
                  "Примите звонок за компьютером. Звук останется на телефоне или в его гарнитуре."),
          name: t("Phone", "Звонки"), origin: [t("Incoming call", "Входящий звонок")], send: t("Show on Mac", "На Mac"),
          app: "Bridgey", destination: [element("strong", t("Incoming call", "Входящий звонок")), element("span", t("Answer  ·  Decline", "Принять  ·  Отклонить"))],
          result: t("Call controls on Mac", "Управление звонком на Mac")
        };
      case "music": {
        const bars = element("div");
        bars.className = "equalizer";
        bars.dataset.playing = String(playing);
        bars.setAttribute("aria-hidden", "true");
        for (let i = 0; i < 13; i++) bars.append(element("i"));
        return {
          title: t("Music on Mac.", "Музыка на Mac."), subtitle: t("Remote on Android.", "Пульт на Android."),
          lead: t("Choose a player on Mac. Try the phone button in this silent demo.",
                  "Выберите плеер на Mac. Попробуйте кнопку на телефоне в примере без звука."),
          name: "Music", origin: [element("b", "Blue Bay"), element("br"), "June"], send: action, app: "Music",
          destination: [element("strong", "Blue Bay"), bars],
          result: playing ? t("0.6 · Playing on Mac", "0.6 · Играет на Mac") : t("0.6 · Paused on Mac", "0.6 · Пауза на Mac")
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
      byId("result").textContent = t("Demo · ", "Пример · ") + scene.result;
    };
    if (!animate || matchMedia("(prefers-reduced-motion: reduce)").matches) {
      finish();
      return;
    }
    byId("destination").replaceChildren(element("span", "…"));
    byId("result").textContent = t("Demo · Sending…", "Пример · Отправка…");
    void stage.offsetWidth;
    stage.classList.add("moving");
    timer = setTimeout(finish, 860);
  }

  function localize() {
    document.documentElement.lang = t("en", "ru");
    document.title = t("Bridgey — Connect Android and Mac over Wi-Fi", "Bridgey — Android и Mac по Wi-Fi");
    byId("lang").textContent = t("RU", "EN");
    byId("lang").setAttribute("aria-label", t("Русский", "English"));
    document.querySelector(".scenarios").setAttribute("aria-label", t("Examples", "Примеры"));
    for (const [el, en] of labels) el.textContent = t(en, el.dataset.ru);
    for (const [el, en] of controls) el.setAttribute("aria-label", t(en, el.dataset.labelRu));
    for (const link of document.querySelectorAll('a[href^="privacy/"]')) {
      link.href = "privacy/index.html" + t("", "#ru");
    }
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
  byId("lang").addEventListener("click", () => {
    ru = !ru;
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
