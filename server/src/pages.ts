import type { ConsentDescription } from "@cloudflare/workers-oauth-provider";

export const escape = (value: string) => value.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

const STYLE = `
  :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
  body { max-width: 30rem; margin: 3rem auto; padding: 0 1.25rem; line-height: 1.5; }
  h1 { font-size: 1.4rem; margin-bottom: .5rem; }
  .muted { opacity: .7; font-size: .9rem; }
  .warn { border-left: 3px solid #d97706; padding-left: .75rem; }
  .error { border-left: 3px solid #dc2626; padding-left: .75rem; }
  input[name=code] { font: 600 1.5rem ui-monospace, monospace; letter-spacing: .2em; width: 100%;
    box-sizing: border-box; padding: .5rem .75rem; text-transform: uppercase; }
  .buttons { display: flex; gap: .75rem; margin-top: 1rem; }
  button { font-size: 1rem; padding: .6rem 1.2rem; border-radius: .5rem; cursor: pointer; }
  button[value=approve] { background: #2563eb; color: white; border: 0; }
`;

function page(title: string, body: string): string {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title)}</title><style>${STYLE}</style></head><body>${body}</body></html>`;
}

export function consentPage(details: ConsentDescription, handle: string, error?: string): string {
  const name = escape(details.clientName);
  const origin = details.clientDomain
    ? `Published by <strong>${escape(details.clientDomain)}</strong>.`
    : "This app registered itself; its name is not verified.";
  return page(
    `Link ${details.clientName} to iCloud Drive`,
    `<h1>Let ${name} use your iCloud Drive?</h1>
<p>${origin} Access goes to <strong>${escape(details.redirectHost)}</strong>.</p>
${details.redirectIsLoopback ? '<p class="warn"><strong>This sends access to an app on this computer.</strong> Continue only if you just started linking from it.</p>' : ""}
<p>${name} will be able to list, search, read, create, change, move and trash files in your iCloud Drive while your Mac is on.</p>
${error ? `<p class="error">${escape(error)}</p>` : ""}
<form method="post">
  <input type="hidden" name="handle" value="${escape(handle)}">
  <label for="code">Pairing code from the iRelay menu on your Mac</label>
  <input id="code" name="code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false"
         maxlength="12" placeholder="XXXX-XXXX" autofocus>
  <p class="muted">On your Mac: click the iRelay icon in the menu bar → Link Claude.</p>
  <div class="buttons">
    <button name="decision" value="approve">Link</button>
    <button name="decision" value="deny">Cancel</button>
  </div>
</form>`,
  );
}

export function messagePage(title: string, message: string, status = 400): Response {
  return new Response(page(title, `<h1>${escape(title)}</h1><p>${escape(message)}</p>`), {
    status,
    headers: { "Content-Type": "text/html; charset=utf-8" },
  });
}

export function homePage(publicUrl: string): Response {
  return new Response(
    page(
      "iRelay: your iCloud Drive in Claude",
      `<h1>iRelay</h1>
<p>Lets Claude list, search, read and edit files in your iCloud Drive, on any device, through your Mac.</p>
<ol>
  <li>Install the iRelay app on your Mac and keep it running.</li>
  <li>In Claude: Settings → Connectors → Add custom connector, and paste <code>${escape(publicUrl)}/mcp</code>.</li>
  <li>When asked, type the pairing code shown by iRelay on your Mac.</li>
</ol>
<p class="muted">Your Apple ID password is never asked for. Files stay on your Mac and in iCloud; this server only relays requests.</p>
<p class="muted">Open source: <a href="https://github.com/Rens-Dev/irelay">github.com/Rens-Dev/irelay</a>. Not affiliated with Apple. iCloud is a trademark of Apple Inc.</p>`,
    ),
    { headers: { "Content-Type": "text/html; charset=utf-8" } },
  );
}
