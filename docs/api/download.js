// The actual "Download for Mac" button points here instead of straight at
// the GitHub release asset. This increments a persistent counter (Vercel
// KV) that survives every future DMG re-upload, then redirects to the
// real file — GitHub's own per-asset download count resets to 0 every
// time the asset is replaced, which happens on every app update, so it
// can't tell you a lifetime total on its own.
//
// RELEASE CHECKLIST: this URL and docs/appcast.xml both hardcode the
// release tag — cutting a new version means updating BOTH (see git
// history: every release is this two-file ritual).
const DMG_URL = "https://github.com/reneezhang99/to-do-app/releases/download/v1.8.5/Tood.dmg";

// Link unfurlers (Slack, iMessage, Twitter) and crawlers hit shared links
// with HEAD/GET before any human clicks. Method-gate plus a coarse bot
// filter keeps the "Total downloads" number an actual download count.
const BOT_UA = /bot|crawler|spider|preview|facebookexternalhit|slackbot|twitterbot|discordbot|whatsapp|telegram|curl|wget/i;

export default async function handler(req, res) {
  res.setHeader("Cache-Control", "no-store");

  if (req.method !== "GET") {
    // Still redirect (a HEAD probe deserves the right answer), just never
    // count it.
    res.writeHead(302, { Location: DMG_URL });
    res.end();
    return;
  }

  const kvUrl = process.env.KV_REST_API_URL;
  const kvToken = process.env.KV_REST_API_TOKEN;
  const isBot = BOT_UA.test(req.headers["user-agent"] || "");

  // Count before redirecting: on Vercel a function can be frozen the moment
  // the response ends, so a fire-and-forget counter would silently stop
  // counting. The try/catch means a counter hiccup never blocks the download.
  if (kvUrl && kvToken && !isBot) {
    try {
      await fetch(`${kvUrl}/incr/tood_downloads`, {
        headers: { Authorization: `Bearer ${kvToken}` },
      });
    } catch (err) {
      console.error("download counter increment failed", err);
    }
  }

  res.writeHead(302, { Location: DMG_URL });
  res.end();
}
