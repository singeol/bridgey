"use strict";

// Keep the fragment local. No analytics, fetch, storage or automatic launch.
const invitation = location.search ? "" : location.hash;
if (location.hash || location.search) history.replaceState(null, "", "/pair/");
const language = navigator.language.split("-")[0];
const labels = {
  ru: ["Подключись к Mac", "Продолжай, только если код был на твоём Mac.", "Открыть Bridgey", "Открой Bridgey на Android и выбери «Сканировать QR-код». Покажи новый код на Mac и отсканируй его в течение 90 секунд."],
  de: ["Mit dem Mac verbinden", "Fahre nur fort, wenn du den Code auf deinem eigenen Mac gescannt hast.", "Bridgey öffnen", "Öffne Bridgey auf Android und wähle „QR-Code scannen“. Scanne einen neuen Code auf deinem Mac innerhalb von 90 Sekunden."],
  es: ["Conecta tu Mac", "Continúa solo si has escaneado el código de tu propio Mac.", "Abrir Bridgey", "Abre Bridgey en Android y elige «Escanear código QR». Escanea un código nuevo en tu Mac en 90 segundos."],
  fr: ["Connexion au Mac", "Continuez uniquement si vous avez scanné le code sur votre propre Mac.", "Ouvrir Bridgey", "Dans Bridgey sur Android, choisissez « Scanner le code QR ». Scannez un nouveau code affiché sur votre Mac dans les 90 secondes."],
  pt: ["Conecte seu Mac", "Continue apenas se você leu o código no seu próprio Mac.", "Abrir Bridgey", "Abra o Bridgey no Android e escolha a opção de ler o QR code. Leia um novo código no Mac em até 90 segundos."],
  hi: ["Mac से कनेक्ट करें", "तभी आगे बढ़ें जब आपने अपने Mac पर दिख रहा कोड स्कैन किया हो।", "Bridgey खोलें", "Android पर Bridgey खोलें और QR कोड स्कैन करने का विकल्प चुनें। 90 सेकंड में अपने Mac पर नया कोड स्कैन करें।"],
};
const button = document.querySelector("button");
const promptText = document.querySelector("#prompt");
if (Object.hasOwn(labels, language)) {
  document.documentElement.lang = language;
  const [title, prompt, action, help] = labels[language];
  document.title = title + " · Bridgey";
  document.querySelector("h1").textContent = title;
  promptText.textContent = prompt;
  button.textContent = action;
  document.querySelector("#help").textContent = help;
}

// A browser may keep a camera link in a tab even after Android verification.
// Only an explicit tap may hand it to the Bridgey package.
function privateAddress(host) {
  const octets = host.split(".");
  if (octets.length !== 4 || !octets.every(o => /^(0|[1-9][0-9]{0,2})$/.test(o) && Number(o) <= 255)) return false;
  const [a, b] = octets.map(Number);
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168);
}
const match = /^#1:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:([0-9.,]{7,63})$/.exec(invitation);
if (match) {
  const hosts = match[1].split(",");
  if (hosts.length <= 4 && new Set(hosts).size === hosts.length && hosts.every(privateAddress)) {
    button.hidden = promptText.hidden = false;
    button.addEventListener("click", () => {
      location.href = "intent://bridgey.ai/pair/" + invitation +
        "#Intent;scheme=https;package=dev.bridgey.android;end";
    });
  }
}
