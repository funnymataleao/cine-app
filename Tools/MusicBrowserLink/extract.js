// Self-contained function used inside the normal YouTube Music page.
// Reads only music renderer metadata; never reads credentials or cookies.
function collectMusicPage(mode, fixtureRoot, expectedURL) {
  const arr = x => Array.isArray(x) ? x : [];
  const obj = x => x && typeof x === "object" ? x : {};
  const text = x => typeof x === "string" ? x : typeof x?.simpleText === "string" ? x.simpleText : arr(x?.runs).map(r => r.text || "").join("");
  const clipped = (x, n) => String(x || "").trim().slice(0, n);
  const validID = x => typeof x === "string" && /^[A-Za-z0-9_-]{1,300}$/.test(x);
  const roots = [];
  const leafNames = ["musicTwoRowItemRenderer", "musicResponsiveListItemRenderer", "musicCardShelfRenderer", "playlistPanelVideoRenderer"];
  const shelfNames = ["musicCarouselShelfRenderer", "musicShelfRenderer", "musicPlaylistShelfRenderer", "gridRenderer", "musicGridRenderer", "musicCardShelfRenderer"];
  function values(root, name) {
    const out = [], seen = new WeakSet();
    function visit(node, depth) {
      if (!node || typeof node !== "object" || depth > 32 || seen.has(node)) return;
      seen.add(node);
      if (Array.isArray(node)) { for (const x of node) visit(x, depth + 1); return; }
      for (const [k,v] of Object.entries(node)) {
        if (k === name) out.push(v);
        else visit(v, depth + 1);
      }
    }
    visit(root, 0);
    return out;
  }
  const first = (root, key) => values(root, key).find(x => x && typeof x === "object") || {};
  function endpointKind(b) {
    const type = b?.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType || "";
    const id = b?.browseId || "";
    if (type.includes("ALBUM") || id.startsWith("MPRE")) return "album";
    if (type.includes("PLAYLIST") || id.startsWith("VL")) return "playlist";
    if (type.includes("ARTIST") || type.includes("USER_CHANNEL") || id.startsWith("UC")) return "artist";
    return null;
  }
  function thumbnail(node) {
    const all = values(node.thumbnailRenderer || node.thumbnail || node.foregroundThumbnail || node.thumbnailDetails, "thumbnails").flatMap(arr)
      .sort((a,b) => Number(b.width || 0) - Number(a.width || 0));
    for (const t of all) {
      try {
        const u = new URL(t.url);
        if (u.protocol === "https:" && !u.username && !u.password &&
            ["i.ytimg.com","i9.ytimg.com","yt3.ggpht.com","yt3.googleusercontent.com","lh3.googleusercontent.com"].includes(u.hostname)) return u.href.slice(0,2000);
      } catch {}
    }
    return null;
  }
  function duration(t) {
    if (!/^\d{1,2}:\d{2}(:\d{2})?$/.test(t || "")) return null;
    const nums = t.split(":").map(Number);
    return nums.slice(1).every(n => n < 60) ? nums.reduce((a,b) => a*60+b,0) : null;
  }
  function parseItem(node, renderer) {
    node = obj(node);
    const flex = arr(node.flexColumns).map(c => c.musicResponsiveListItemFlexColumnRenderer?.text);
    const titleField = node.title || flex[0];
    const title = clipped(text(titleField),500);
    if (!title) return null;
    const meta = flex.length ? flex.slice(1) : [node.subtitle || node.longBylineText || node.shortBylineText];
    const subtitle = clipped(meta.map(text).filter(Boolean).join(" • "),1000);
    const runs = meta.flatMap(x => arr(x?.runs));
    const endpoints = [node.navigationEndpoint, ...arr(titleField?.runs).map(r => r.navigationEndpoint)].filter(Boolean);
    const browse = endpoints.map(e => e.browseEndpoint).find(b => endpointKind(b));
    const watch = endpoints.map(e => e.watchEndpoint).find(Boolean) || {};
    const overlay = node.overlay || node.thumbnailOverlay;
    const play = first(overlay, "watchEndpoint");
    const playlist = first(overlay || node.buttons, "watchPlaylistEndpoint");
    const videoID = node.videoId || node.playlistItemData?.videoId || watch.videoId || play.videoId;
    const playlistID = playlist.playlistId || watch.playlistId || play.playlistId;
    let kind = endpointKind(browse), id = browse?.browseId;
    if (kind === "playlist") id = id.replace(/^VL/, "");
    const type = watch.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType ||
      play.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType || "";
    if (!kind && videoID) {
      // The website's music renderers can represent official music videos,
      // but user-uploaded non-music video results are not imported.
      if (type.includes("UGC")) return null;
      kind = type.includes("OMV") ? "video" : "song"; id = videoID;
    } else if (!kind && playlistID) { kind = "playlist"; id = playlistID; }
    if (!kind || !validID(id)) return null;
    const artists = [], seen = new Set();
    let album = null;
    for (const r of runs) {
      const b = r.navigationEndpoint?.browseEndpoint;
      const name = clipped(r.text,500);
      if (!name || !validID(b?.browseId)) continue;
      if (endpointKind(b) === "artist" && !seen.has(b.browseId)) {
        seen.add(b.browseId); artists.push({id:b.browseId,name});
      }
      if (!album && endpointKind(b) === "album") album = {id:b.browseId,title:name};
    }
    const candidates = [...arr(node.fixedColumns).map(c => text(c.musicResponsiveListItemFixedColumnRenderer?.text)), ...runs.map(r=>r.text), text(node.lengthText)];
    return {id,kind,title,subtitle,artists:artists.slice(0,30),album,thumbnail:thumbnail(node),
      duration:candidates.map(duration).find(x=>x!==null) ?? null,
      explicit:values(node.badges || node.subtitleBadges || node.inlineBadges,"iconType").includes("MUSIC_EXPLICIT_BADGE"),
      playlistId:validID(playlistID) ? playlistID : kind === "playlist" ? id : null};
  }
  const unique = items => {
    const seen = new Set();
    return items.filter(x => x && !seen.has(x.kind + ":" + x.id) && seen.add(x.kind + ":" + x.id));
  };
  function parseItems(root) {
    const out = [];
    // Preserve the actual order within a shelf or playlist.
    const seen = new WeakSet();
    function visit(node, depth) {
      if (!node || typeof node !== "object" || depth > 32 || seen.has(node)) return;
      seen.add(node);
      if (Array.isArray(node)) { node.forEach(x => visit(x,depth+1)); return; }
      for (const [k,v] of Object.entries(node)) {
        if (leafNames.includes(k)) {
          const item = parseItem(v,k);
          if (item) out.push(item);
          if (k === "musicCardShelfRenderer") visit(v?.contents,depth+1);
        } else visit(v,depth+1);
      }
    }
    visit(root,0);
    return unique(out);
  }
  function parseShelves(root) {
    const out = [];
    const seen = new WeakSet();
    function visit(node,depth) {
      if (!node || typeof node !== "object" || depth > 32 || seen.has(node)) return;
      seen.add(node);
      if (Array.isArray(node)) { node.forEach(x=>visit(x,depth+1)); return; }
      for (const [k,v] of Object.entries(node)) {
        if (shelfNames.includes(k)) {
          const title = clipped(text(v?.title || first(v?.header,"musicCarouselShelfBasicHeaderRenderer").title || first(v?.header,"gridHeaderRenderer").title),500);
          const items = parseItems(v?.contents || v?.items || (k === "musicCardShelfRenderer" ? {[k]:v} : []));
          if (items.length) out.push({title,items:items.slice(0,500)});
        } else visit(v,depth+1);
      }
    }
    visit(root,0);
    return out;
  }
  if (fixtureRoot) roots.push(fixtureRoot);
  else {
    if (location.origin !== "https://music.youtube.com") return {shelves:[],items:[],loginRequired:true,ready:false};
    if (expectedURL) {
      const expected = new URL(expectedURL);
      const actual = new URL(location.href);
      const routes = {
        likes:["/browse/VLLM"], albums:["/browse/FEmusic_liked_albums"],
        playlists:["/browse/FEmusic_liked_playlists"], history:["/browse/FEmusic_history"],
        home:["/browse/FEmusic_home"]
      };
      const pathMatches = actual.pathname.replace(/\/$/,"") === expected.pathname.replace(/\/$/,"") ||
        (routes[mode] || []).includes(actual.pathname) ||
        (mode === "playlist" && actual.pathname === "/browse/VL"+expected.searchParams.get("list"));
      const listMatches = !expected.searchParams.has("list") ||
        expected.searchParams.get("list") === actual.searchParams.get("list") ||
        actual.pathname === "/browse/VL"+expected.searchParams.get("list");
      if (!pathMatches || !listMatches) return {shelves:[],items:[],loginRequired:false,ready:false};
    }
    const types = {
      "ytmusic-carousel-shelf-renderer":"musicCarouselShelfRenderer",
      "ytmusic-shelf-renderer":"musicShelfRenderer",
      "ytmusic-playlist-shelf-renderer":"musicPlaylistShelfRenderer",
      "ytmusic-grid-renderer":"gridRenderer",
      "ytmusic-card-shelf-renderer":"musicCardShelfRenderer",
      "ytmusic-two-row-item-renderer":"musicTwoRowItemRenderer",
      "ytmusic-responsive-list-item-renderer":"musicResponsiveListItemRenderer"
    };
    const visible = el => !el.closest("[hidden], [aria-hidden=true], ytmusic-player-page") && el.getClientRects().length > 0;
    const sectionNodes = [...document.querySelectorAll("ytmusic-browse-response, ytmusic-section-list-renderer, "+Object.keys(types).join(", "))].filter(visible);
    // Take renderer data attached to the displayed page. Never inspect browser storage.
    for (const el of sectionNodes) {
      const data = el.data || el.__data?.data;
      if (data && typeof data === "object") roots.push(types[el.localName] && !data[types[el.localName]] ? {[types[el.localName]]:data} : data);
    }
    // Normal DOM links are a fallback if a renderer's data property changes.
    if (!roots.length) {
      const cards = [];
      for (const el of sectionNodes.filter(e => ["ytmusic-two-row-item-renderer","ytmusic-responsive-list-item-renderer"].includes(e.localName))) {
        const links = [...el.querySelectorAll("a[href]")];
        const link = links.find(a => a.closest(".title, #title") || a.classList.contains("ytmusic-responsive-list-item-renderer")) ||
                     links.find(a => /\/watch\?|\/playlist\?|\/browse\//.test(a.getAttribute("href") || ""));
        if (!link) continue;
        try {
          const u = new URL(link.href,location.origin);
          if (u.origin !== location.origin) continue;
          let id = u.searchParams.get("v") || u.searchParams.get("list") || u.pathname.split("/browse/")[1];
          if (!validID(id)) continue;
          let kind = u.searchParams.has("v") ? "song" : u.searchParams.has("list") || id.startsWith("VL") ? "playlist" : id.startsWith("MPRE") ? "album" : id.startsWith("UC") ? "artist" : null;
          if (!kind) continue;
          const title = clipped(link.textContent || link.getAttribute("title"),500);
          if (!title) continue;
          let artwork = null;
          const src = el.querySelector("img")?.currentSrc;
          if (src) {
            const image = new URL(src);
            if (image.protocol==="https:" && ["i.ytimg.com","i9.ytimg.com","yt3.ggpht.com","yt3.googleusercontent.com","lh3.googleusercontent.com"].includes(image.hostname)) artwork = image.href;
          }
          id = kind === "playlist" ? id.replace(/^VL/,"") : id;
          cards.push({id,kind,title,subtitle:clipped(el.querySelector(".subtitle, .secondary-flex-columns")?.textContent,1000),artists:[],album:null,thumbnail:artwork,duration:null,explicit:false,playlistId:kind==="playlist"?id:null});
        } catch {}
      }
      return {shelves:[],items:unique(cards),loginRequired:!![...document.querySelectorAll("a[href^='https://accounts.google.com']")].find(visible),ready:sectionNodes.length>0};
    }
    if ([...document.querySelectorAll("a[href^='https://accounts.google.com']")].some(visible)) {
      return {shelves:[],items:[],loginRequired:true,ready:true};
    }
  }
  let shelves = [];
  const shelfKeys = new Set();
  for (const root of roots) {
    for (const shelf of parseShelves(root)) {
      const key = shelf.title + "|" + shelf.items.slice(0,3).map(i=>i.id).join(",");
      if (!shelfKeys.has(key)) { shelfKeys.add(key); shelves.push(shelf); }
    }
  }
  let selectedRoots = roots;
  if (["likes","playlist","albums","playlists"].includes(mode)) {
    const keys = ["likes","playlist"].includes(mode) ? ["musicPlaylistShelfRenderer"] : ["gridRenderer","musicGridRenderer"];
    const matching = roots.flatMap(root => keys.flatMap(k => values(root,k).map(v=>v.contents || v.items || [])));
    if (matching.some(x=>parseItems(x).length)) selectedRoots=matching;
  }
  const items = unique(selectedRoots.flatMap(parseItems));
  return {shelves:shelves.slice(0,100),items,loginRequired:false,ready:roots.length>0};
}

if (typeof module !== "undefined") module.exports = collectMusicPage;
