import assert from 'node:assert/strict';
import test from 'node:test';
import {
  joinFrontmatter,
  incompleteStreamingMarkdownTailMarkers,
  looksLikeMarkdownSyntax,
  normalizeHtmlBreaks,
  normalizeMarkdownSource,
  normalizeMarkdownOutput,
  parseTSV,
  protectCurrencyDollars,
  splitFrontmatter,
} from '../src/markdownRules';

test('document boundary rules preserve frontmatter and extended Markdown on round-trip', () => {
  const source = [
    '---',
    'title: Round trip',
    '---',
    '',
    '\\[\\[Note\\|Alias\\]\\] and \\=\\=marked\\=\\= and ^\\[footnote]',
    '',
    '`\\[\\[inline code\\]\\]`',
    '',
    '```md',
    '\\[\\[fenced code\\]\\]',
    '```',
  ].join('\n');
  const document = splitFrontmatter(source);
  const output = joinFrontmatter(document.frontmatter, document.body);

  assert.equal(output, [
    '---',
    'title: Round trip',
    '---',
    '',
    '[[Note\\|Alias]] and ==marked== and ^[footnote]',
    '',
    '`\\[\\[inline code\\]\\]`',
    '',
    '```md',
    '\\[\\[fenced code\\]\\]',
    '```',
  ].join('\n'));
  assert.equal(joinFrontmatter(document.frontmatter, normalizeMarkdownOutput(document.body)), output);
  assert.equal(normalizeMarkdownOutput('literal ` before [[Note]]'), 'literal \\` before [[Note]]');
});

test('HTML break normalization changes prose but leaves inline and fenced code untouched', () => {
  const source = [
    'first<br>second',
    '`inline<br>code`',
    '```html',
    '<br>',
    '```',
  ].join('\n');

  assert.equal(normalizeHtmlBreaks(source), [
    'first  ',
    'second',
    '`inline<br>code`',
    '```html',
    '<br>',
    '```',
  ].join('\n'));
  assert.equal(normalizeHtmlBreaks('<br />\n\n> <br>'), '<br />\n\n> <br>');
});

test('currency dollars are protected at parse time without touching formulas, escapes, or code', () => {
  assert.equal(
    protectCurrencyDollars('Price $5, range $10–$20, escaped \\$5, formula $x_1 + y$ and `$8`.\n```\n$9\n```'),
    'Price \\$5, range \\$10–\\$20, escaped \\$5, formula $x_1 + y$ and `$8`.\n```\n$9\n```',
  );
  assert.equal(normalizeMarkdownOutput(protectCurrencyDollars('$5 / $10–$20')), '$5 / $10–$20');
  assert.equal(protectCurrencyDollars('$1+1$ and $5$'), '$1+1$ and $5$');
});

test('source matrix keeps user documents literal and repairs only explicit paste and Agent math', () => {
  const cases = {
    userDocument: normalizeMarkdownSource('\\(x^2\\) and $$y$$ and $5', 'userDocument'),
    userPaste: normalizeMarkdownSource('\\(x^2\\) and $5', 'userPaste'),
    agentGenerated: normalizeMarkdownSource('$$x^2$$\n[ y = \\beta ]\n\\hat y and $5', 'agentGenerated'),
    internalFragment: normalizeMarkdownSource('$x^2$ and $5', 'internalFragment'),
  };
  assert.equal(cases.userDocument, '\\(x^2\\) and $$y$$ and \\$5');
  assert.equal(cases.userPaste, '$x^2$ and \\$5');
  assert.equal(cases.agentGenerated, '$$\nx^2\n$$\n$$\ny = \\beta\n$$\n\\hat{y} and \\$5');
  assert.equal(cases.internalFragment, '$x^2$ and \\$5');
});

test('normalization preserves valid and incomplete formula source for lossless editing', () => {
  assert.equal(normalizeMarkdownSource('$\\frac{a}{b}$', 'userDocument'), '$\\frac{a}{b}$');
  assert.equal(normalizeMarkdownSource('$\\frac{a}{$', 'userDocument'), '$\\frac{a}{$');
  assert.equal(normalizeMarkdownSource('$\\unknown{x}$', 'agentGenerated'), '$\\unknown{x}$');
});

test('chat streaming identifies only unfinished trailing emphasis markers', () => {
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('前文 *'), [{ marker: '*', index: 3, rankFromEnd: 1 }]);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('前文 **粗'), [{ marker: '**', index: 3, rankFromEnd: 1 }]);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('前文 **粗体**'), []);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('前文 ~~删除'), [{ marker: '~~', index: 3, rankFromEnd: 1 }]);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('前文 __强调'), [{ marker: '__', index: 3, rankFromEnd: 1 }]);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('链接 [材料：讲义] 与 $5'), []);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('代码 `const value = "**"`'), []);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers('转义 \\** 不隐藏'), []);
  assert.deepEqual(
    incompleteStreamingMarkdownTailMarkers('**未闭合 与转义 \\**'),
    [{ marker: '**', index: 0, rankFromEnd: 2 }],
  );
  assert.deepEqual(
    incompleteStreamingMarkdownTailMarkers(`**${'字'.repeat(158)}`),
    [{ marker: '**', index: 0, rankFromEnd: 1 }],
  );
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers(`**${'字'.repeat(159)}`), []);
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers(`**${'字'.repeat(161)}`), []);
  assert.deepEqual(
    incompleteStreamingMarkdownTailMarkers(`${'字'.repeat(161)}**尾`),
    [{ marker: '**', index: 161, rankFromEnd: 1 }],
  );
  assert.deepEqual(incompleteStreamingMarkdownTailMarkers(`\`\`\`md\n**源码`), []);
});

test('paste probe flags Markdown clipboard text and leaves plain prose alone', () => {
  const flagged = [
    '# 标题',
    '## 二级标题',
    '> 引用一行',
    '- 无序列表',
    '* 星号列表',
    '1. 有序列表',
    '---',
    '```js\nconst x = 1;\n```',
    '| 列 | 表 |',
    '**粗体**',
    '__下划线粗体__',
    '~~删除线~~',
    '==高亮==',
    '`行内代码`',
    '$x^2$',
    '$\\mathcal{F}(x)$',
    '$$\\frac{a}{b}$$',
    '[链接](https://example.com)',
    '![图片](https://example.com/i.png)',
    '[[双链]]',
    '[[双链|别名]]',
    '> [!note] 提示块',
    '---\ntitle: x\n---',
    '普通段落\n\n第二段 **粗体** 收尾',
  ];
  for (const value of flagged) {
    assert.equal(looksLikeMarkdownSyntax(value), true, `expected flagged: ${value}`);
  }
  const plain = [
    '',
    '   ',
    '普通中文段落,没有任何特殊符号。',
    'Price is $100 and range $10–$20',
    'a * b = c',
    'snake_case_name',
    'C:\\path\\to\\file',
    '1 + 1 = 2',
    '100% done',
    '字里行间有 $ 美元符号也是单只',
  ];
  for (const value of plain) {
    assert.equal(looksLikeMarkdownSyntax(value), false, `expected plain: ${value}`);
  }
  // The probe runs on normalized paste text, so currency protection applies first.
  const normalizedPaste = normalizeMarkdownSource('报价 $100 起,**加粗** 提示', 'userPaste');
  assert.equal(looksLikeMarkdownSyntax(normalizedPaste), true);
  const normalizedPlainPaste = normalizeMarkdownSource('报价 $100 起,不加粗', 'userPaste');
  assert.equal(looksLikeMarkdownSyntax(normalizedPlainPaste), false);
});

test('emphasis boundary punctuation gets a space so CommonMark accepts the closer', () => {
  // 全角冒号收尾的粗体,闭合 delimiter 后紧跟汉字,CommonMark 会原样显示星号。
  const agentReport = normalizeMarkdownSource('**第一优先：**已有制造基础和客户验证的核心零部件；', 'agentGenerated');
  assert.equal(agentReport, '**第一优先：** 已有制造基础和客户验证的核心零部件；');

  const userDoc = normalizeMarkdownSource('**报告定位：**行业研究框架。', 'userDocument');
  assert.equal(userDoc, '**报告定位：** 行业研究框架。');

  // opener 侧:普通文字后紧跟以标点开头的强调,CommonMark 拒绝开启。
  const opener = normalizeMarkdownSource('已有**“引号强调”**内容', 'userDocument');
  assert.equal(opener, '已有 **“引号强调”** 内容');

  // 合法强调一个字符都不动。
  const legal = normalizeMarkdownSource('**粗体**正常、**结尾。** 后有空格', 'userDocument');
  assert.equal(legal, '**粗体**正常、**结尾。** 后有空格');

  // 代码块与行内代码不参与修正。
  const code = normalizeMarkdownSource('```\n**保留：**原样\n```以及 `**行内：**` 结束', 'userDocument');
  assert.equal(code, '```\n**保留：**原样\n```以及 `**行内：**` 结束');
});

test('trailing whitespace before a closing delimiter is stripped so the pair closes', () => {
  const agentCase = normalizeMarkdownSource('**但具身智能的范围更广 **，还包括工业移动机器人', 'agentGenerated');
  assert.equal(agentCase, '**但具身智能的范围更广**，还包括工业移动机器人');
  const plainBold = normalizeMarkdownSource('**A** 和 **B** 互不相扰', 'userDocument');
  assert.equal(plainBold, '**A** 和 **B** 互不相扰');
});

test('CJK closing emphasis before punctuation stays paired on load, edit and paste', () => {
  for (const text of ['先看**横轴单位**，再比较。', '看**频率**。', '看**甲**、**乙**!', '先**甲**后**乙**.', '看**甲**（注）再看**乙**。', '`先看**错误**，`']) {
    for (const source of ['userDocument', 'userPaste', 'agentGenerated'] as const) {
      assert.equal(normalizeMarkdownSource(text, source), text);
    }
  }
});

test('a chat selection preserves a spreadsheet between paragraphs without converting source code', () => {
  const table = '信号\t频率\t周期\n甲\t40 Hz\t25 ms';
  for (const end of ['', '\n', '\r\n\r\n']) {
    assert.deepEqual(parseTSV(table + end, false), [['信号', '频率', '周期'], ['甲', '40 Hz', '25 ms']]);
  }
  const mixed = '比较\n\n$$\n\\frac{1}{T}\n$$\n\n' + table + '\n\n说明。';
  assert.equal(parseTSV(mixed, true), null);
  assert.equal(normalizeMarkdownSource(mixed, 'userPaste'),
    mixed.replace(table, '| 信号 | 频率 | 周期 |\n| --- | --- | --- |\n| 甲 | 40 Hz | 25 ms |'));
  for (const code of ['```tsv\n' + table + '\n```', 'A\tB\nC\tD\tE', '\tindent\n\ttext']) {
    assert.equal(normalizeMarkdownSource(code, 'userPaste'), code);
  }
  assert.equal(normalizeMarkdownSource(mixed, 'userDocument'), mixed);
});
