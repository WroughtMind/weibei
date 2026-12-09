#!/usr/bin/env python3
"""验证真实工作流的任务、关键步骤、失败门槛及发布后官网刷新条件。"""
import copy
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

import yaml

from ci_native_reuse import STAMP

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = yaml.safe_load((ROOT / '.github/workflows/pr-checks.yml').read_text())
JOBS = WORKFLOW['jobs']
PAGES = yaml.safe_load((ROOT / '.github/workflows/pages.yml').read_text())


def expression_value(expression, context):
    if isinstance(expression, bool):
        return expression
    expression = expression.removeprefix('${{').removesuffix('}}').strip()
    def value(match):
        result = context
        for part in match[0].split('.'):
            result = result[part]
        return repr(result)
    expression = re.sub(r'\b(?:github|needs|steps|inputs)(?:\.[\w-]+)+', value, expression)
    expression = expression.replace('always()', 'True').replace('cancelled()', repr(context.get('cancelled', False)))
    expression = expression.replace('failure()', repr(context.get('failure', False)))
    expression = expression.replace('&&', ' and ').replace('||', ' or ')
    expression = re.sub(r'!(?!=)', ' not ', expression)
    expression = re.sub(r"'[^']*'|\btrue\b|\bfalse\b", lambda m: {'true': 'True', 'false': 'False'}.get(m[0], m[0]), expression)
    return eval(expression.strip(), {'__builtins__': {}}, {})


def condition(expression, context):
    return bool(expression_value(expression, context))


def selected(scopes, full=False, event='pull_request', jobs=JOBS, publish=False, candidate_run='', diagnostic=''):
    scopes = {'native_reuse_run': '', **scopes}
    results, active_steps, pending = {}, {}, dict(jobs)
    while pending:
        for key, job in list(pending.items()):
            dependencies = job.get('needs', [])
            if isinstance(dependencies, str):
                dependencies = [dependencies]
            if any(dep not in results for dep in dependencies):
                continue
            context = {
                'github': {'event_name': event}, 'inputs': {'full_suite': full, 'publish': publish, 'candidate_run': candidate_run, 'diagnostic_scenario': diagnostic},
                'needs': {dep: {'result': results[dep], 'outputs': scopes} for dep in dependencies},
                'steps': {step['id']: {'outcome': 'success', 'outputs': scopes} for step in job.get('steps', []) if 'id' in step},
            }
            expr = job.get('if', True)
            deps_ok = all(results[dep] == 'success' for dep in dependencies)
            explicit_status = isinstance(expr, str) and ('always()' in expr or 'cancelled()' in expr)
            running = (deps_ok or explicit_status) and condition(expr, context)
            results[key] = 'success' if running else 'skipped'
            active_steps[key] = {step.get('id') for step in job.get('steps', [])
                                 if running and condition(step.get('if', True), context)}
            del pending[key]
            break
        else:
            raise AssertionError('检查任务依赖存在循环或缺失')
    return {key for key, result in results.items() if result == 'success'}, active_steps


def require_steps(jobs, steps, job, expected):
    assert job in jobs and expected <= steps[job], (job, '漏跑必要步骤', expected - steps.get(job, set()))
    assert not JOBS[job].get('continue-on-error', False)
    for step in JOBS[job]['steps']:
        if step.get('id') in expected:
            assert not step.get('continue-on-error', False), (job, step['id'], '不得忽略失败')


# 在真实 Git 差异上验证分类，不能用“官网以外全算 App”的目录规则。
with tempfile.TemporaryDirectory() as directory:
    def git(*args):
        return subprocess.check_output(['git', '-C', directory, *args], text=True).strip()
    git('init', '-q')
    git('-c', 'user.name=CI Check', '-c', 'user.email=ci@example.invalid', 'commit', '--allow-empty', '-qm', 'base')
    scenarios = [
        ('官网', ['website/style.css', '.github/workflows/pages.yml'], {'website-check'}),
        ('发布说明和设计文档', ['Docs/releases/README.md', 'DesignSystem/README.md', 'LICENSE'], set()),
        ('工具测试', ['script/homebrew/generate_cask.test.mjs'], {'tools-check'}),
        ('GenUI 构建', ['script/build_genui.mjs'], {'editor-check', 'catalyst-check'}),
        ('检查编排', ['.github/workflows/pr-checks.yml', 'script/check_ci_routing.py'], set()),
        ('官网与应用混合', ['website/app.js', 'Sources/WeiBei/Stores/WorkspaceStore.swift'], {'website-check', 'app-check', 'editor-check', 'catalyst-check'}),
        ('正式会话代码', ['App/Sources/ConversationController.swift'], {'catalyst-check'}),
        ('应用自检启动器', ['script/run_self_check.py'], {'app-check', 'catalyst-check'}),
        ('原生窗口组件', ['App/WindowBridge/NativeWindowBridge.swift'], {'catalyst-check'}),
        ('原生启动与共享业务', ['App/Sources/AppDelegate.swift'], {'app-check', 'editor-check', 'catalyst-check'}),
        ('原生与共享代码混合', ['App/Sources/ConversationController.swift', 'Sources/WeiBeiCore/StudyAgentRuntime.swift'], {'app-check', 'catalyst-check'}),
        ('正式工程配置', ['App/project.yml'], {'catalyst-check'}),
        ('编辑器专用测试', ['Sources/WeiBeiWebEditorCheck/main.swift', 'Sources/WeiBei/WebEditor/test/selection.test.ts'], {'editor-check', 'catalyst-check'}),
        ('编辑器生产代码', ['Sources/WeiBei/WebEditor/src/editor.ts'], {'app-check', 'editor-check', 'catalyst-check'}),
        ('编辑器配置', ['tsconfig.editor.json'], {'editor-check', 'catalyst-check'}),
        ('字体原件', ['DesignSystem/assets/fonts/Mplus1p-Light.ttf'], {'editor-check', 'catalyst-check'}),
        ('字体生成工具', ['script/convert_editor_fonts.py'], {'editor-check', 'catalyst-check'}),
        ('字体工具依赖', ['script/editor-font-requirements.txt'], {'editor-check', 'catalyst-check'}),
        ('缓存输入', ['.github/actions/catalyst-cache/action.yml', 'script/ci_cache_key.py'], {'catalyst-check'}),
        ('编译复用检查', ['script/check_build_reuse.py'], {'catalyst-check'}),
        ('发布接力', ['script/release.py', 'script/release_candidate.py', 'script/verify_public_release.py'], set()),
        ('版本号', ['VERSION'], set()),
        ('原生 UI 测试', ['App/UITests/OnboardingUITests.swift'], {'catalyst-check'}),
        ('发布接力与应用混合', ['script/release.py', 'App/Sources/ConversationController.swift'], {'catalyst-check'}),
        ('定向诊断入口', ['.github/workflows/diagnose.yml'], {'catalyst-check'}),
        ('安装包声明', ['PRIVACY.md'], {'catalyst-check'}),
        ('打包脚本', ['script/build_release_dmg.sh'], {'catalyst-check'}),
        ('安装包体积政策回归', ['script/check_package_size_policy.py'], {'catalyst-check'}),
        ('会话验收脚本', ['App/script/check-ci.sh'], {'catalyst-check'}),
        ('图标生成工具', ['DesignSystem/scripts/build-icns.ts'], {'tools-check', 'catalyst-check'}),
        ('依赖清单', ['package.json'], {'tools-check', 'app-check', 'editor-check', 'catalyst-check'}),
    ]
    for label, paths, expected in scenarios:
        base = git('rev-parse', 'HEAD')
        for name in paths:
            path = Path(directory) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(label)
        git('add', '.')
        git('-c', 'user.name=CI Check', '-c', 'user.email=ci@example.invalid', 'commit', '-qm', label)
        output = subprocess.check_output(['bash', str(ROOT / 'script/ci_changed_scopes.sh'), base, 'HEAD'], cwd=directory, text=True)
        scopes = dict(line.split('=') for line in output.splitlines())
        jobs, steps = selected(scopes)
        assert jobs - {'scope', 'fast-check'} == expected, (label, jobs, expected)
        if scopes['code'] == 'true':
            require_steps(jobs, steps, 'app-check', {'compile', 'core', 'dev'})
        if any(scopes[k] == 'true' for k in ['code', 'editor', 'release', 'acceptance']):
            require_steps(jobs, steps, 'scope', {'native'})
            require_steps(jobs, steps, 'catalyst-check', {'input_stamp', 'dependencies'})
        else:
            assert 'native' not in steps['scope'], label
        if scopes['acceptance'] == 'true':
            require_steps(jobs, steps, 'catalyst-check', {'native_full_screen', 'acceptance'})
        elif 'catalyst-check' in jobs:
            assert not {'native_full_screen', 'acceptance', 'reuse'} & steps['catalyst-check'], label
        if scopes['editor'] == 'true':
            require_steps(jobs, steps, 'editor-check', {'dependencies', 'editor', 'cleanliness'})
        if scopes['agent'] == 'true' or scopes['data_safety'] == 'true':
            require_steps(jobs, steps, 'app-check', {'safety'})
        if scopes['tools'] == 'true':
            require_steps(jobs, steps, 'tools-check', {'dependencies', 'tools'})
        if scopes['website'] == 'true':
            require_steps(jobs, steps, 'website-check', {'website'})
        if scopes['release'] == 'true':
            expected_release = {'dependencies', 'compile', 'launch', 'package'}
            if scopes['acceptance'] == 'true':
                expected_release.add('reuse')
            require_steps(jobs, steps, 'catalyst-check', expected_release)
        elif 'catalyst-check' in jobs:
            assert not {'compile', 'reuse', 'launch', 'package'} & steps['catalyst-check'], label
        if label == '官网':
            manual_jobs, manual_steps = selected(scopes, True, 'workflow_dispatch')
            assert manual_jobs == set(JOBS) - {'diagnostic'}, '手动完整检查必须保留全部验证'
            require_steps(manual_jobs, manual_steps, 'app-check', {'compile', 'core', 'dev', 'safety'})
            require_steps(manual_jobs, manual_steps, 'editor-check', {'dependencies', 'editor', 'cleanliness'})
            assert 'native' not in manual_steps['scope']
        if label == '编辑器专用测试':
            reused_jobs, _ = selected({**scopes, 'native_reuse_run': '123'})
            assert reused_jobs == {'scope', 'editor-check', 'fast-check'}, reused_jobs
            manual_jobs, _ = selected({**scopes, 'native_reuse_run': '123'}, True, 'workflow_dispatch')
            assert 'catalyst-check' in manual_jobs
        print(f'{label}: 任务与必要步骤正确')

    base = git('rev-parse', 'HEAD')
    git('mv', 'Sources/WeiBeiCore/StudyAgentRuntime.swift', 'Sources/WeiBei/WebEditor/test/renamed.swift')
    git('-c', 'user.name=CI Check', '-c', 'user.email=ci@example.invalid', 'commit', '-qm', 'move a production source into test scope')
    output = subprocess.check_output(['bash', str(ROOT / 'script/ci_changed_scopes.sh'), base, 'HEAD'], cwd=directory, text=True)
    assert 'code=true' in output.splitlines(), '移走原有应用代码仍需触发编译'

# 定向诊断只运行选择的架构/场景，不覆盖 PR 门禁或启动完整检查。
for scenario in ('picker', 'toolbar', 'conversation', 'business'):
    diagnostic_jobs, _ = selected({}, event='workflow_dispatch', diagnostic=scenario)
    assert diagnostic_jobs == {'diagnostic'}

# 确认测试本身能识别“任务启动了，但实际编译被条件关闭”。
mutated = copy.deepcopy(JOBS)
compile_step = next(s for s in mutated['app-check']['steps'] if s.get('id') == 'compile')
compile_step['if'] = False
jobs, steps = selected(dict.fromkeys(['code', 'agent', 'editor', 'data_safety', 'release', 'acceptance', 'tools', 'website'], 'true'), jobs=mutated)
try:
    require_steps(jobs, steps, 'app-check', {'compile'})
except AssertionError:
    pass
else:
    raise AssertionError('回归检查没有发现编译步骤被关闭')

# 两种架构只共享范围判断；普通 PR 只跑 arm64，release 改动与手动全量检查跑双架构。
assert JOBS['app-check']['needs'] == JOBS['editor-check']['needs'] == JOBS['catalyst-check']['needs'] == 'scope'
assert JOBS['catalyst-check']['strategy']['matrix']['include'] == '${{ fromJSON(needs.scope.outputs.catalyst_matrix) }}'
scope_run = next(step for step in JOBS['scope']['steps'] if step.get('id') == 'scope')['run']
assert '[{"arch":"arm64","runner":"macos-26"},{"arch":"x86_64","runner":"macos-26-intel"}]' in scope_run
assert '[{"arch":"arm64","runner":"macos-26"}]' in scope_run
stamp_step = next(step for step in JOBS['catalyst-check']['steps'] if step.get('id') == 'input_stamp')
assert stamp_step['name'] == STAMP + '${{ needs.scope.outputs.native_input_key }}'
# 已验证最新主线组合的 PR 合入后不再重复启动应用检查。
assert 'push' not in WORKFLOW.get('on', WORKFLOW.get(True, {}))

# 执行工作流真实汇总脚本；需要的任务 skipped 也不能被当作通过。
gate = JOBS['fast-check']
for event, name in [('pull_request', '快速编译与核心自检'), ('workflow_dispatch', '手动检查汇总')]:
    assert expression_value(gate['name'], {'github': {'event_name': event}}) == name, '手动结果不得覆盖 PR 合并门槛'
assert condition(gate['if'], {'github': {'event_name': 'pull_request'}, 'inputs': {'diagnostic_scenario': ''}})
assert set(gate['needs']) == set(JOBS) - {'fast-check', 'diagnostic'}
outputs = dict.fromkeys(['code', 'agent', 'editor', 'data_safety', 'release', 'acceptance', 'tools', 'website'], 'true')
for failed_job in [None, *gate['needs']]:
    for outcome in (['success'] if failed_job is None else ['failure', 'cancelled', 'skipped']):
        results = {name: {'result': 'success', 'outputs': outputs if name == 'scope' else {}} for name in gate['needs']}
        if failed_job:
            results[failed_job]['result'] = outcome
        env = {**os.environ, 'RESULTS': json.dumps(results), 'FULL_SUITE': 'false', 'EVENT_NAME': 'pull_request'}
        run = subprocess.run(['bash', '-e', '-c', gate['steps'][0]['run']], env=env, capture_output=True)
        assert (run.returncode == 0) == (failed_job is None), (failed_job, outcome)

for event, reused_run, native_result, editor_result, expected in [
    ('pull_request', '123', 'skipped', 'success', True),
    ('pull_request', '123', 'failure', 'success', False),
    ('pull_request', '123', 'cancelled', 'success', False),
    ('pull_request', '123', 'skipped', 'failure', False),
    ('pull_request', '123', 'skipped', 'skipped', False),
    ('pull_request', 'unknown', 'skipped', 'success', False),
    ('workflow_dispatch', '123', 'skipped', 'success', False),
]:
    results = {name: {'result': 'success', 'outputs': {}} for name in gate['needs']}
    results['scope']['outputs'] = {**outputs, 'native_reuse_run': reused_run}
    results['catalyst-check']['result'] = native_result
    results['editor-check']['result'] = editor_result
    env = {**os.environ, 'RESULTS': json.dumps(results), 'FULL_SUITE': 'true', 'EVENT_NAME': event}
    run = subprocess.run(['bash', '-e', '-c', gate['steps'][0]['run']], env=env, capture_output=True)
    assert (run.returncode == 0) == expected, (event, reused_run, native_result, editor_result)

# 发布流程成功后刷新官网，失败/取消/非主线不能触发部署。
trigger = PAGES.get('on', PAGES.get(True, {}))['workflow_run']
release = yaml.safe_load((ROOT / '.github/workflows/release.yml').read_text())
diagnose = yaml.safe_load((ROOT / '.github/workflows/diagnose.yml').read_text())
# UI 或签名验证失败仍能保存编译结果；取消运行和未成功初始化缓存时不能写缓存。
for job in [JOBS['catalyst-check'], release['jobs']['build'], diagnose['jobs']['diagnose']]:
    save_cache = next(step for step in job['steps'] if step.get('id') == 'failed_cache')
    for failed, cancelled, restored, expected in [
        (True, False, 'success', True), (False, False, 'success', False),
        (True, True, 'success', False), (True, False, 'failure', False),
        (True, False, 'skipped', False),
    ]:
        context = {'failure': failed, 'cancelled': cancelled, 'steps': {'catalyst_cache': {'outcome': restored}}}
        assert condition(save_cache['if'], context) == expected, '失败缓存保存条件不符'
# 验证安装包不能意外公开；真正发布仍然只接受主线。
release_inputs = release.get('on', release.get(True, {}))['workflow_dispatch']['inputs']
assert release_inputs['publish']['default'] is False
source_gate = next(step for step in release['jobs']['authorize']['steps'] if step.get('id') == 'source')
for publish in [False, True]:
    release_jobs, _ = selected({}, event='workflow_dispatch', jobs=release['jobs'], publish=publish)
    assert {'authorize', 'build', 'prepare'} <= release_jobs, '不公开时也必须生成完整候选集合'
    assert ('publish' in release_jobs) == publish, '候选验证不得公开版本'
    assert condition(release['jobs']['publish']['if'], {'inputs': {'publish': publish}, 'needs': {'authorize': {'result': 'success'}, 'prepare': {'result': 'success'}}}) == publish
    for ref in ['refs/heads/main', 'refs/heads/codex/signing-check']:
        env = {**os.environ, 'PUBLISH_RELEASE': str(publish).lower(), 'RELEASE_REF': ref, 'EXPECTED_SOURCE': '', 'CURRENT_SOURCE': 'a' * 40, 'CANDIDATE_RUN': ''}
        run = subprocess.run(['bash', '-e', '-c', source_gate['run']], env=env, capture_output=True)
        assert (run.returncode == 0) == (not publish or ref == 'refs/heads/main')
for publish in (False, True):
    reused_jobs, _ = selected({}, event='workflow_dispatch', jobs=release['jobs'], publish=publish, candidate_run='123')
    assert reused_jobs == ({'authorize', 'prepare', 'publish'} if publish else {'authorize', 'prepare'}), '复用候选不得再次编译'

assert trigger['workflows'] == [release['name']] and trigger['types'] == ['completed']
for failed in ('authorize', 'prepare'):
    for outcome in ('failure', 'cancelled', 'skipped'):
        needs = {'authorize': {'result': 'success'}, 'prepare': {'result': 'success'}}
        needs[failed]['result'] = outcome
        assert not condition(release['jobs']['publish']['if'], {'inputs': {'publish': True}, 'needs': needs})
for outcome, branch, expected in [('success', 'main', True), ('failure', 'main', False), ('cancelled', 'main', False), ('success', 'feature', False)]:
    context = {'github': {'event_name': 'workflow_run', 'event': {'workflow_run': {'conclusion': outcome, 'head_branch': branch}}}}
    assert condition(PAGES['jobs']['build']['if'], context) == expected
assert PAGES['jobs']['build']['steps'][0]['with']['ref'] == 'main'
print('编译关闭识别、并行依赖、失败门槛、发布后官网刷新: 通过')
