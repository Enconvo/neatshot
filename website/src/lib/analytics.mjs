// Website analytics (GA4), for this site only.
// Runs only on neatshot.app, never on *.pages.dev or localhost, and not at all under GPC or Do Not Track.
// This file only ships with the website. Optional native app diagnostics use separate SDKs and consent.
export const MEASUREMENT_ID = "G-31VJJMVXXY";
const HOSTS = ["neatshot.app", "www.neatshot.app"];
// Campaign parameters kept on page_location and forwarded to DMG downloads.
export const CAMPAIGN_KEYS = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "ref"];
const FIRST_TOUCH = "neatshot_first_touch";

// The first page of a visit records where it came from, so a download several pages later is still credited.
// sessionStorage only: it ends with the tab, and nothing is set in a cookie.
function firstTouch(win, doc) {
  try {
    const saved = win.sessionStorage.getItem(FIRST_TOUCH);
    if (saved) return JSON.parse(saved);
  } catch {}
  const params = new URLSearchParams(win.location.search);
  const touch = {};
  for (const k of CAMPAIGN_KEYS) if (params.get(k)) touch[k] = params.get(k).slice(0, 100);
  try {
    const host = new URL(doc.referrer).hostname;
    if (!HOSTS.includes(host)) touch.entry_ref = host;
  } catch {}
  try { win.sessionStorage.setItem(FIRST_TOUCH, JSON.stringify(touch)); } catch {}
  return touch;
}

// A DMG link (/download/latest or /download/*.dmg) gets the first touch, placement and locale as query parameters,
// which the download counter (functions/_middleware.js) records.
const isDmgLink = (url) => url.pathname === "/download/latest" || /^\/download\/[^/]+\.dmg$/.test(url.pathname);

export function startAnalytics(win = window, doc = document) {
  if (!HOSTS.includes(win.location.hostname)) return;
  if (win.__neatshotAnalytics) return;
  win.__neatshotAnalytics = true;
  const touch = firstTouch(win, doc);
  const tracking = !(win.navigator.globalPrivacyControl || win.navigator.doNotTrack === "1");

  let context = null;
  if (tracking) {
    const params = new URLSearchParams(win.location.search);
    const kept = new URLSearchParams();
    for (const k of CAMPAIGN_KEYS) if (params.get(k)) kept.set(k, params.get(k));
    const canonical = new URL(win.location.pathname, "https://neatshot.app").href + (kept.toString() ? `?${kept}` : "");
    let referrer = "";
    try { referrer = new URL(doc.referrer).origin + "/"; } catch {}
    win.dataLayer = win.dataLayer || [];
    win.gtag = win.gtag || function () { win.dataLayer.push(arguments); };
    win.gtag("js", new Date());
    win.gtag("config", MEASUREMENT_ID, {
      send_page_view: false,
      allow_google_signals: false,
      allow_ad_personalization_signals: false,
      page_location: canonical,
      page_referrer: referrer,
    });
    context = {
      site_name: "neatshot",
      page_location: canonical,
      page_path: win.location.pathname,
      page_title: doc.title,
      page_referrer: referrer,
      locale: doc.documentElement.dataset.locale || "",
      transport_type: "beacon",
    };
    win.gtag("event", "page_view", context);
    const script = doc.createElement("script");
    script.async = true;
    script.src = `https://www.googletagmanager.com/gtag/js?id=${MEASUREMENT_ID}`;
    doc.head.appendChild(script);
  }

  const onClick = (event) => {
    if (event.defaultPrevented || (event.type === "auxclick" && event.button !== 1)) return;
    const link = event.target?.closest?.("a[href]");
    if (!link) return;
    let url;
    try { url = new URL(link.href, win.location.href); } catch { return; }
    const placement = link.dataset.placement || "other";
    if (link.dataset.download !== undefined) {
      if (url.origin === win.location.origin && isDmgLink(url)) {
        for (const [k, v] of Object.entries(touch)) url.searchParams.set(k, v);
        url.searchParams.set("placement", placement);
        if (link.dataset.locale) url.searchParams.set("locale", link.dataset.locale);
        link.href = url.href;
      }
      if (context) win.gtag("event", "download_clicked", {
        ...context,
        placement,
        locale: link.dataset.locale || context.locale,
        version: link.dataset.version || "",
        link_type: isDmgLink(url) ? "dmg" : "download_page",
      });
      return;
    }
  };
  doc.addEventListener("click", onClick);
  doc.addEventListener("auxclick", onClick);
}
