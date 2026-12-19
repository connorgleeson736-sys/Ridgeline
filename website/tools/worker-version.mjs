// The live version of a Worker, and putting a version back live (the website
// workflow's rollback when the deployed site fails its checks).
//   node tools/worker-version.mjs current            → prints the live version id
//   node tools/worker-version.mjs restore <version>  → makes that version live
// Needs CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN; SITE_WORKER (default razorback-maps).
const account = process.env.CLOUDFLARE_ACCOUNT_ID, token = process.env.CLOUDFLARE_API_TOKEN;
if (!account || !token) throw new Error('Set CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN');
const script = process.env.SITE_WORKER || 'razorback-maps';
const url = `https://api.cloudflare.com/client/v4/accounts/${account}/workers/scripts/${script}/deployments`;
const headers = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };
const [command, version] = process.argv.slice(2);

if (command === 'current') {
  const r = await fetch(url, { headers });
  if (!r.ok) throw new Error(`deployments: ${r.status} ${(await r.text()).slice(0, 300)}`);
  const live = (await r.json()).result?.deployments?.[0];
  const top = live?.versions?.slice().sort((a, b) => b.percentage - a.percentage)[0];
  if (!top) throw new Error('no live version');
  console.log(top.version_id);
} else if (command === 'restore' && version) {
  const r = await fetch(url, { method: 'POST', headers, body: JSON.stringify({ strategy: 'percentage', versions: [{ version_id: version, percentage: 100 }], annotations: { 'workers/message': 'Rollback: the deployed site failed its checks' } }) });
  if (!r.ok) throw new Error(`rollback: ${r.status} ${(await r.text()).slice(0, 300)}`);
  console.log(`restored ${version}`);
} else {
  throw new Error('usage: worker-version.mjs current | restore <version>');
}
