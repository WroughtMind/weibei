#!/usr/bin/env bash
set -euo pipefail
# Real windows are permitted only on the isolated CI desktop.
[[ "${CI:-}" == true ]] || { echo '本机候选请在画中画验收。' >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
SCENARIO=all
if (( $# > 0 )); then
  [[ $# == 2 && "$1" == --scenario ]] || { echo 'usage: check-ci.sh [--scenario all|conversation|business|picker|toolbar]' >&2; exit 2; }
  SCENARIO="$2"
fi
case "$SCENARIO" in all|conversation|business|picker|toolbar) ;; *) echo 'unknown diagnostic scenario' >&2; exit 2 ;; esac
# Dispatch each isolated acceptance recording once, using its original runner input.
case "$WEIBEI_TARGET_ARCH/$SCENARIO" in
  x86_64/conversation) SCENARIO=memory ;;
  x86_64/business) SCENARIO=lookup ;;
  x86_64/picker) SCENARIO=styles ;;
  x86_64/toolbar) SCENARIO=scale ;;
  arm64/conversation) SCENARIO=memory ;;
  arm64/business) SCENARIO=reading ;;
  arm64/picker) SCENARIO=sources ;;
  arm64/toolbar) SCENARIO=scale ;;
esac
export WEIBEI_ACCEPTANCE_SCENARIO="$SCENARIO"
python3 App/script/business-server.test.py
node --test App/script/floating-label-check.test.mjs App/script/mermaid-measurement-observer.test.mjs App/script/mermaid-mounted-label-geometry.test.mjs
CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/weibei-business-ci.XXXXXX")"
python3 App/script/business-server.py --output "$CHECK_DIR" > "$CHECK_DIR/server.log" 2>&1 &
server_pid=$!
mkdir -p App/Evidence
save_evidence() {
  if [[ -f "${CHECK_SUPPORT:-$CHECK_DIR}/Results/demo-running" ]]; then
    touch "$CHECK_SUPPORT/Results/demo-stop"
    for _ in {1..35}; do [[ ! -f "$CHECK_SUPPORT/Results/demo-done" ]] || break; sleep 0.2; done
  fi
  for asset in demo-clip.mp4 demo-chat.png demo-settings.png demo-stream.png demo-copy.png demo-copiedquestion.png demo-copyfailure.png demo-followup.png demo-panes.png demo-floating.png demo-formula.png demo-question.png demo-restored.png demo-table.png demo-overflow.png demo-reading.png demo-remember.png demo-chat-dark.png demo-settled-night.png demo-theme-reflow.png demo-stop.png demo-note.png demo-bubble.png demo-switch.png demo-released.png demo-scale.png demo-reordered.png demo-longdraft.png demo-shortdraft.png demo-return.png demo-pdfselection.png demo-lesson.png demo-pasted.png demo-search.png demo-export.png demo-opened.png demo-nextpage.png demo-lastpage.png; do
    [[ ! -f "${CHECK_SUPPORT:-$CHECK_DIR}/Results/$asset" ]] || cp "$CHECK_SUPPORT/Results/$asset" "App/Evidence/ci-$asset"
  done
  if [[ -n "${record_pid:-}" ]]; then kill "$record_pid" 2>/dev/null || true; fi
  kill "$server_pid" 2>/dev/null || true
  for file in "$CHECK_DIR/server.log" "$CHECK_DIR/requests.jsonl" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/latest.json" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/window.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-probe-failure.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Workspace/business-check.json" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Workspace/business-failure.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-composers.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-discussion.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-discussion-mist.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-capsule-main.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-capsule-hover.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-copy-feedback.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/workspace-status-compact.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-capsule-floating.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-quote-main.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-quote-main-visible.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-quote-floating.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-quote-floating-resize.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/connection-cards.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/confirmed-import.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/contextual-pickers.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/selection-rich-answer.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/floating-rich-diagnostic.json" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/reasoning-composer.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/composer-prediction.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/"onboarding-*.png \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/toolbar-navigation.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/toolbar-panes.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Results/toolbar-actions.png" \
    "${CHECK_SUPPORT:-$CHECK_DIR}/Workspace/quit-save.json"; do
    [[ ! -f "$file" ]] || cp "$file" "App/Evidence/ci-$(basename "$file")"
  done
}
trap save_evidence EXIT
for _ in {1..600}; do
  [[ ! -s "$CHECK_DIR/endpoint.txt" ]] || break
  kill -0 "$server_pid"
  sleep 0.1
done
[[ -s "$CHECK_DIR/endpoint.txt" ]] || { cat "$CHECK_DIR/server.log" >&2; echo '测试服务未就绪' >&2; exit 1; }
WEIBEI_BUSINESS_CHECK_ENDPOINT="$(cat "$CHECK_DIR/endpoint.txt")"
export WEIBEI_BUSINESS_CHECK_ENDPOINT
export WEIBEI_BUNDLE_IDENTIFIER="com.changfenhuang.weibei.ci.$(uuidgen | tr '[:upper:]' '[:lower:]').businesscheck"
export WEIBEI_ACCEPTANCE_CHECKS=1
if [[ "$SCENARIO" == toolbar ]]; then
  # An ephemeral feed and key are scoped to this uniquely identified check App.
  export WEIBEI_SPARKLE_FEED_URL="$WEIBEI_BUSINESS_CHECK_ENDPOINT/appcast.xml"
  WEIBEI_SPARKLE_PUBLIC_KEY="$(swift -e '
    import Foundation
    import CryptoKit
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    print(key.publicKey.rawRepresentation.base64EncodedString())
  ' "$CHECK_DIR/key")"
  export WEIBEI_SPARKLE_PUBLIC_KEY
fi
./script/build_and_run.sh package
export CHECK_APP="$ROOT/dist/acceptance/魏碑.app"
export CHECK_SUPPORT="$HOME/Library/Application Support/$WEIBEI_BUNDLE_IDENTIFIER"
swiftc -parse-as-library App/script/record-chat.swift -o "$CHECK_DIR/window-record"
"$CHECK_DIR/window-record" "$CHECK_SUPPORT/Results" > App/Evidence/ci-record.log 2>&1 &
record_pid=$!
export CHECK_SOURCE="$(git rev-parse HEAD)"
if [[ "$SCENARIO" == toolbar ]]; then
  # Offer the check App's own archive to a lower-build copy, stopping at Ready.
  sign=.build/catalyst-packages/artifacts/sparkle/Sparkle/bin/sign_update
  plist="$CHECK_APP/Contents/Info.plist"
  ditto -c -k --keepParent "$CHECK_APP" "$CHECK_DIR/update.zip"
  enclosure="$("$sign" --ed-key-file "$CHECK_DIR/key" "$CHECK_DIR/update.zip")"
  cat > "$CHECK_DIR/appcast.xml" <<XML
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel><item>
<sparkle:version>$(plutil -extract CFBundleVersion raw "$plist")</sparkle:version>
<sparkle:shortVersionString>$(cat VERSION) (CI)</sparkle:shortVersionString>
<description>隔离验收版 · 顶栏更新入口与下载进度</description>
<enclosure url="$WEIBEI_BUSINESS_CHECK_ENDPOINT/update.zip" type="application/octet-stream" $enclosure/>
</item></channel></rss>
XML
  "$sign" --ed-key-file "$CHECK_DIR/key" "$CHECK_DIR/appcast.xml"
  plutil -replace CFBundleVersion -string 0 "$plist"
  codesign --force --sign - --preserve-metadata=entitlements,flags "$CHECK_APP"
  codesign --verify --deep --strict "$CHECK_APP"
fi
mkdir -p App/Evidence
python3 - <<'PY'
import json, os, shutil, subprocess, sys, tempfile, time
from pathlib import Path
app = os.environ['CHECK_APP']
support = Path(os.environ['CHECK_SUPPORT'])
source = os.environ['CHECK_SOURCE']
evidence = Path('App/Evidence')
scenario = os.environ['WEIBEI_ACCEPTANCE_SCENARIO']

def launch(argument):
    subprocess.run(['open', '-n', '-W', app, '--args', argument], check=True, timeout=360)

def verify(path, source_key, status=None):
    result = json.loads(path.read_text())
    assert result[source_key] == source and result['source_dirty'] is False, result
    assert result['platform'] == 'Mac Catalyst', result
    assert result['checks'] and all(v == 'passed' for v in result['checks'].values()), result
    assert status is None or result['status'] == status, result
    return result

conversation = None
if scenario == 'all':
    launch('--self-check')
    conversation = verify(support / 'Results/latest.json', 'source_revision')
required_conversation_checks = {
    'empty_conversation_scroll_does_not_load_history', 'hover_strip_attachment_preserves_input',
    'prepend_preserves_reading_text', 'resize_preserves_reading_paragraph',
    'drag_reflows_visible_only_then_converges', 'closing_conversation_releases_width_worker',
    'stream_keeps_unchanged_blocks_and_tail', 'replay_stop_complete_and_history_reading',
    'image_arrival_preserves_reading_text', 'cross_paragraph_copy_survives_reuse',
    'selection_primary_press_reverse_and_capsule', 'card_draft_and_fold_persist',
    'code_highlight_selection_and_scroll_persist', 'math_image_and_diagram_resources',
    'single_long_answer_complete_and_revisitable',
}
if conversation:
    assert conversation['idiom'] == 'mac' and required_conversation_checks <= conversation['checks'].keys(), conversation
    for filename in ['latest.json', 'window.png', 'diagram.png']:
        shutil.copy2(support / 'Results' / filename, evidence / ('ci-conversation-' + filename))
conversation_failure = None
if scenario in ('picker','conversation','sources'):
    # Keep both independent results if the additional typography check fails.
    try:
        launch('--self-check')
        conversation = verify(support / 'Results/latest.json', 'source_revision')
        assert required_conversation_checks <= conversation['checks'].keys()
        print('会话检查通过', len(conversation['checks']), flush=True)
    except Exception as error:
        conversation_failure = error
        print('会话专项失败', str(error)[:2200], flush=True)
    finally:
        for filename in ['latest.json', 'window.png', 'diagram.png']:
            if (support / 'Results' / filename).exists():
                shutil.copy2(support / 'Results' / filename, evidence / ('ci-conversation-' + filename))

business_path = support / 'Workspace/business-check.json'
# Xcode's UI testing service drives real SwiftUI controls from another process.
# The App keeps the file, credential and recovery assertions in the same checks.
ui_log = evidence / 'ci-onboarding-ui.log'
isolated_desktop = (os.environ.get('CI') == 'true' and os.environ.get('GITHUB_ACTIONS') == 'true'
                    and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted')
with ui_log.open('w') as log:
    ui_result = subprocess.run([
        'xcodebuild', '-project', 'App/UITests/WeiBeiOnboardingUI.xcodeproj', '-scheme', 'WeiBeiOnboardingUITests',
        '-destination', 'platform=macOS,arch=' + os.environ['WEIBEI_TARGET_ARCH'],
        '-derivedDataPath', '.build/onboarding-ui-' + os.environ['WEIBEI_TARGET_ARCH'],
        '-resultBundlePath', str(evidence / 'ci-onboarding-ui.xcresult'),
        '-parallel-testing-enabled', 'NO',
        'WEIBEI_CHECK_APP_PATH=' + app,
        'WEIBEI_CI_EXTERNAL_PROMPT_HANDLING=' + ('1' if isolated_desktop else '0'), 'test',
    ], stdout=log, stderr=subprocess.STDOUT)
if ui_result.returncode:
    print(ui_log.read_text()[-16000:])
ui_result.check_returncode()
if scenario == 'conversation':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    required = {'library_recovery', 'chat_opens_without_setup', 'setup_keeps_question', 'all_settings_sections', 'settings_hide_workspace', 'clipboard_omits_version', 'feedback_draft_kept', 'about_remembered', 'sources_and_conflict', 'review_retained', 'sources_preserved'}
    assert required <= focused['checks'].keys()
    if conversation_failure is not None:
        raise conversation_failure
    print('首次建立与恢复、连接重试、设置、反馈与同名导入实测通过。')
    sys.exit(0)
if scenario == 'reading':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    required={'windowed_top_and_steady', 'windowed_picker_esc','fullscreen_top_and_steady', 'fullscreen_picker_esc', 'scrolled_hover_stays', 'scroll_back_to_start'}
    assert required <= focused['checks'].keys(), focused
    print('窗口、全屏的 PDF 首行、浮动纸签、列表单击与 Esc 归位均通过。')
    sys.exit(0)
if scenario == 'sample':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'library_recovery', 'sample_entry_without_account', 'bilingual_sample_entry', 'read_along_without_account', 'wrote_and_saved_note'} <= focused['checks'].keys()
    if conversation_failure is not None: raise conversation_failure
    assert {'disconnected_course_has_reconnect_not_delete','english_course_menu','no_destructive_action_in_recovery','reconnected_same_note_and_excerpts','menu_restored_after_reconnect'} <= focused['checks'].keys()
    print('启动、双语空白三栏、试读、独立笔记与断开课程的重连检查通过。')
    sys.exit(0)
if scenario == 'styles':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'course_rows','open_other_course_chat','excerpt_text_and_remark','close_keeps_context'} <= focused['checks'].keys()
    print('在课程中点击另一条对话、查看摘抄与批注、Esc 关闭后核对文稿与笔记。')
    sys.exit(0)
if scenario == 'memory':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'memory_source_and_filter','original_message_visible','memory_return_clear_of_title','return_opens_memory','filter_and_entry_restored','deleted_has_no_source_link'} <= focused['checks'].keys()
    print('在实际界面从筛选后的学习记忆回到首条消息，再回到原筛选，删除示例来源后检查标记。')
    sys.exit(0)
if scenario == 'sources':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'source_mid_formula','source_copy','source_evidence','failed_read_explained','combined_source','reading_expanded','reading_closed','opens_second_page','combined_source_narrow'} <= focused['checks'].keys()
    if conversation_failure is not None: raise conversation_failure
    assert conversation['checks']['history_refresh_while_older_messages_are_loading'] == 'passed'
    print('工具活动、正文连续性、来源及失败提示实测通过。')
    sys.exit(0)
if scenario == 'excerpt':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'chat_original_source','excerpt_saved','note_original_source'} <= focused['checks'].keys()
    print('实测聊天、保存的笔记用同一个摘录编号定位 PDF 原句。')
    sys.exit(0)
if scenario == 'lookup':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['checks']['match_clear_of_title'] == 'passed'
    assert focused['scenario'] == scenario
    assert {'cold_search','all_chats','course_only','go_to_first','go_to_next','go_back','close_preserves_context','draft_still_present'} <= focused['checks'].keys()
    print('在真实客户端查两门课，按范围切换，打开未加载的讨论并逐次核对屏幕上的匹配原句、关闭和原草稿。')
    sys.exit(0)
if scenario == 'followup':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'focus_scan_once','return_inserts_newline','command_return_sends','memory_text_fully_expanded','profile_text_fully_expanded','sources_and_conflict','sources_preserved','repeat_both_existing','repeat_does_not_create_copy','return_confirms_import_after_destination','new_course_title_accepts_keys','course_title_keeps_return'} <= focused['checks'].keys()
    print('客户端回车、发送、记忆和掌握程度展开、同名导入和二次去重操作通过。')
    sys.exit(0)
if scenario == 'business':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    required = {'cross_run_search','hit_is_on_screen','paste_keeps_formula_table_and_emphasis','saved_math_and_table','a5_table_reaches_last_row','page_headers_repeated','last_cell_on_screen','export_keeps_note'}
    assert required <= focused['checks'].keys()
    print('材料查找、笔记粘贴和 PDF 导出客户端操作通过。')
    sys.exit(0)
if scenario == 'scale':
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    assert {'menu_follows_before','menu_follows_maximum','menu_follows_restored','plain_text_scale_retains_selection','headings_clear_first_lines_maximum'} <= focused['checks'].keys()
    print('划词菜单跟随原选区放大再缩小，草稿仍在，未复制选区附件。')
    sys.exit(0)
if scenario in ('picker', 'toolbar'):
    focused = verify(business_path, 'source', 'diagnostic_passed')
    assert focused['scenario'] == scenario
    required = {'streamed_and_complete','plain_copy_preserved','question_copy_preserved','question_clear_of_title','markdown_copy_preserved','dark_ink','paper_ink','paper_question_after_reflow','paper_question_after_hover','native_tab_hover','wide_answer_scroll','native_stop_keeps_draft','native_stop_display_and_source','floating_question_reflow','feedback_draft_resumed'} if scenario == 'picker' else {
        'paper_tab_diagonal_switch_back', 'only_intended_header', 'passing_pointer_does_not_open', 'vertical_drag_keeps_order', 'plain_text_scale_retains_selection', 'horizontal_drag_preserves_contents', 'copy_mixed_pdf_both_directions'}
    assert required <= focused['checks'].keys()
    shutil.copy2(business_path, evidence / f'ci-{scenario}-diagnostic.json')
    if conversation_failure is not None:
        raise conversation_failure
    print(f'{scenario} 定向诊断通过。')
    sys.exit(0)
verify(business_path, 'source', 'awaiting_reopen')
launch('--exit-after-check')
business = verify(business_path, 'source', 'passed')
required_business_checks = {
    'library_onboarding_failure_retry_picker_cancel_and_recovery',
    'chat_connection_settings_cancel_retry_models_and_draft',
    'native_citation_typography_and_hover_title',
    'active_connection_profile_matches_configuration', 'connection_profile_switch_back',
    'connection_cards_settings_and_authenticated_models',
    'settings_panel_stays_in_original_full_screen_window',
    'material_and_note_pickers_align',
    'confirmed_import_review_copy_and_dismiss',
    'workspace_file_drop_receiver',
    'workspace_external_transfer_preserves_bytes_and_cleans_staging',
    'reopen_original_note_and_session_files', 'mac_idiom_and_isolated_storage',
    'original_update_service_through_native_bridge', 'native_workspace_toolbar_controls',
    'update_popover_first_pointer_click',
    'update_popover_page_anchor_and_first_pointer_click',
    'native_toolbar_reader_pointer_toggle', 'native_toolbar_settings_pointer_open',
    'native_toolbar_agent_pointer_toggle', 'native_toolbar_notes_pointer_toggle',
    'native_toolbar_library_pointer_toggle',
    'native_toolbar_appearance_pointer_toggle',
    'native_toolbar_render_snapshots',
    'native_toolbar_full_screen_settings_pointer_open',
    'native_toolbar_auto_hide_stable_reading',
    'native_toolbar_full_screen_auto_hide_stable_reading',
    'signed_native_window_material', 'original_import_reader_and_editor',
    'original_editor_snapshot_and_note_write_gate', 'signed_bounded_pdf_worker',
    'note_pdf_export_opens_in_app', 'note_pdf_export_defaults_to_preview_without_settings',
    'note_pdf_export_switches_settings_in_place', 'note_pdf_export_updates_preview_after_size_adjustment',
    'note_pdf_export_keeps_direct_choice_after_collapsing',
    'note_pdf_export_keeps_note_selection', 'note_pdf_export_saves_preview_to_disk',
    'waiting_status_not_clipped', 'return_clears_original_composer',
    'status_disappears_at_first_text', 'original_http_agent_tools_and_uikit_stream',
    'composer_prediction_enabled_by_default', 'single_pass_to_focused_composer', 'composer_prediction_fills_draft_without_sending',
    'original_source_navigation', 'original_attachment_loader',
    'image_mounted_in_visible_message', 'original_answer_to_note',
    'selection_chat_composers_and_citation', 'stop_preserves_received_text',
    'divider_batches_widths_and_reflows_during_drag',
    'conversation_appearance_and_scale_after_resize',
    'history_and_long_answer_through_original_messages',
    'floating_math_diagram_and_layout',
    'divider_interface_language_updates',
}
# Require all baseline, floating, language, import, and connection gates; verify() above
# rejects failures in additional gates as well.
assert required_business_checks <= business['checks'].keys(), business
assert business['floating_rich_answer']['body_font_size_pt'] == 13.5, business
assert business['floating_rich_answer']['math_images'] == 2, business
shutil.copy2(business_path, evidence / 'ci-business.json')
shutil.copy2(support / 'Results/workspace.png', evidence / 'ci-business-window.png')
for filename in ['onboarding-library-failure.png', 'onboarding-library-recovered.png', 'onboarding-chat-credentials.png', 'onboarding-chat-rejected.png', 'onboarding-chat-models.png', 'onboarding-chat-ready.png', 'selection-composers.png', 'selection-discussion.png', 'selection-capsule-main.png', 'selection-capsule-floating.png', 'connection-cards.png', 'confirmed-import.png', 'selection-rich-answer.png', 'reasoning-composer.png', 'toolbar-navigation.png', 'toolbar-panes.png', 'toolbar-actions.png']:
    shutil.copy2(support / 'Results' / filename, evidence / ('ci-' + filename))
print(f"{len(conversation['checks']) if conversation else 0} 项会话检查与 {len(business['checks'])} 项原业务保存重开检查通过；含选区胶囊、浮窗 13.5pt 公式与图示、原生工具栏、选区双输入框与引用定位，不替代鼠标、输入法及触控板体验验收。")
if scenario == 'business':
    print('业务定向诊断通过；不替代完整合并检查。')
    sys.exit(0)

with tempfile.TemporaryDirectory(prefix='weibei-quit-check-') as scratch:
    helper = str(Path(scratch) / 'quit')
    subprocess.run(['swiftc', '-o', helper, '-'], input='''
import AppKit
guard let pid = Int32(CommandLine.arguments[1]),
      let app = NSRunningApplication(processIdentifier: pid), app.terminate() else { exit(1) }
''', text=True, check=True)
    running = subprocess.Popen(['open', '-n', '-W', app, '--args', '--quit-save-check'])
    quit_path = support / 'Workspace/quit-save.json'
    deadline = time.monotonic() + 60
    while not quit_path.exists():
        assert running.poll() is None and time.monotonic() < deadline, '退出保存检查未到达写入阶段'
        time.sleep(0.05)
    pending = json.loads(quit_path.read_text())
    assert pending['status'] == 'awaiting_quit', pending
    subprocess.run([helper, str(pending['pid'])], check=True, timeout=10)
    assert running.wait(timeout=60) == 0, '正常退出失败'
    launch('--verify-quit-save')
    saved = json.loads(quit_path.read_text())
    assert saved['status'] == 'passed' and saved['source'] == source and saved['source_dirty'] is False, saved
    shutil.copy2(quit_path, evidence / 'ci-quit-save.json')
print('真实退出并重开后，笔记内容与动作执行状态一致。')
PY
