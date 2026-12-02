chrome.action.onClicked.addListener(tab => {
  let link = "";
  try {
    const url = new URL(tab.url);
    if (url.protocol === "http:" && /^#[0-9a-f]{32}$/i.test(url.hash)) link = url.href;
  } catch {}
  chrome.tabs.create({url: chrome.runtime.getURL("pair.html") + (link ? "#" + encodeURIComponent(link) : "")});
});
