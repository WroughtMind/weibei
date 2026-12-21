import test from 'node:test';
import assert from 'node:assert/strict';
import { matchDownloadAssets, recommendedDownload, installerChecksum } from './download-selection.mjs';

const mac = { platform: 'MacIntel' };
const intel = { name: 'WeiBei-1.0.0-macOS-x86_64.dmg' };
const arm = { name: 'WeiBei-1.0.0-macOS-arm64.dmg' };

test('按芯片匹配 DMG，缺包时不借用另一架构或校验文件', () => {
  assert.deepEqual(matchDownloadAssets([intel, arm]), { 'mac-intel': intel, 'mac-arm64': arm });
  assert.equal(matchDownloadAssets([arm, { name: intel.name + '.sha256' }])['mac-intel'], undefined);
});

test('通用包同时支持两种架构，有专用包时优先使用', () => {
  const universal = { name: 'WeiBei-macOS-universal.dmg' };
  assert.deepEqual(matchDownloadAssets([universal, arm]), { 'mac-arm64': arm, 'mac-intel': universal });
});

test('浏览器报告架构时不创建 WebGL 上下文', async () => {
  for (const [architecture, id] of [['arm', 'mac-arm64'], ['x86', 'mac-intel'], ['x64', 'mac-intel']]) {
    const userAgentData = { platform: 'macOS', getHighEntropyValues: async keys => {
      assert.deepEqual(keys, ['architecture']);
      return { architecture };
    } };
    assert.equal(await recommendedDownload({ userAgentData }, () => assert.fail()), id);
  }
});

test('Safari 和 Firefox 仅在图形设备名称明确时给出推荐', async () => {
  for (const [renderer, id] of [
    ['ANGLE (Apple, Apple M4 Pro)', 'mac-arm64'], ['Intel(R) Iris', 'mac-intel'],
    ['AMD Radeon Pro 5500M', 'mac-intel'], ['Radeon Pro', 'mac-intel'],
    ['Apple GPU', null], ['Apple Metal', null], ['', null]
  ]) {
    assert.equal(await recommendedDownload(mac, () => renderer), id);
  }
});

test('架构请求被拒绝时读取显卡，不在其他平台和 iPad 上推荐 Mac 包', async () => {
  const userAgentData = { getHighEntropyValues: async () => { throw Error(); } };
  assert.equal(await recommendedDownload({ ...mac, userAgentData }, () => 'Intel Iris'), 'mac-intel');
  for (const device of [{ platform: 'Linux' }, { ...mac, maxTouchPoints: 5 }]) {
    assert.equal(await recommendedDownload(device, () => assert.fail()), null);
  }
});

test('禁用图形上下文时保留手动选择', async () => {
  assert.equal(await recommendedDownload(mac, () => { throw Error(); }), null);
});

test('只复制完整的安装包校验值', () => {
  const digest = '1234abcd'.repeat(8);
  assert.equal(installerChecksum({ digest: 'sha256:' + digest }), digest);
  for (const input of [undefined, null, 'sha256:abcd', 'sha512:' + digest, 'sha256:' + digest + '0']) {
    assert.equal(installerChecksum({ digest: input }), '');
  }
});
