export const downloadTargets = [
  {
    id: 'mac-arm64',
    label: { zh: 'Apple 芯片', en: 'Apple silicon' },
    menuLabel: { zh: 'macOS · Apple 芯片', en: 'macOS · Apple silicon' },
    matches: name => name.endsWith('.dmg') && /(arm64|aarch64|apple[-_. ]?silicon)/.test(name) && !/universal/.test(name)
  },
  {
    id: 'mac-intel',
    label: { zh: 'Intel 芯片', en: 'Intel' },
    menuLabel: { zh: 'macOS · Intel 芯片', en: 'macOS · Intel' },
    matches: name => name.endsWith('.dmg') && /(x86_64|x64|intel)/.test(name) && !/universal/.test(name)
  }
];

export const matchDownloadAssets = assets => {
  const universalMac = assets.find(asset => {
    const name = String(asset.name || '').toLowerCase();
    return name.endsWith('.dmg') && /universal/.test(name);
  });
  return Object.fromEntries(downloadTargets.map(target => [
    target.id,
    assets.find(asset => target.matches(String(asset.name || '').toLowerCase())) ||
      (target.id.startsWith('mac-') ? universalMac : undefined)
  ]));
};

export async function recommendedDownload(device, readRenderer) {
  const platform = device.userAgentData?.platform || device.platform || '';
  if (!/mac|darwin/i.test(platform) || device.maxTouchPoints > 1) return null;
  try {
    const hints = await device.userAgentData?.getHighEntropyValues?.(['architecture']);
    if (/^(arm|arm64|aarch64)$/i.test(hints?.architecture)) return 'mac-arm64';
    if (/^(x86|x86_64|x64)$/i.test(hints?.architecture)) return 'mac-intel';
  } catch { /* The browser may withhold client hints. */ }
  let renderer;
  try { renderer = readRenderer(); } catch { return null; }
  if (/\bApple M\d+/i.test(renderer)) return 'mac-arm64';
  if (/\b(Intel|AMD|Radeon)\b/i.test(renderer)) return 'mac-intel';
  return null;
}

export function installerChecksum(asset) {
  const digest = asset?.digest?.match(/^sha256:([0-9a-f]{64})$/i);
  return digest?.[1] ?? '';
}
