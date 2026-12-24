#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'

require_relative 'customer_ui_action_sweep'

class SaneBooksCustomerUIActionSweepTest < Minitest::Test
  STAGING_ROOT = File.expand_path('..', __dir__)
  MANIFEST_SRC = File.join(STAGING_ROOT, 'Tests', 'CustomerUIActions.yml')
  SWEEP_SCRIPT = File.join(STAGING_ROOT, 'scripts', 'customer_ui_action_sweep.rb')

  def test_script_removes_historical_screenshots_and_declaration_guards
    source = File.read(SWEEP_SCRIPT)
    refute_includes(source, '2026-08-04', 'Must not cite nonexistent historical 2026-08-04 e2e screenshots')
    refute_includes(source, 'ACTION_GUARDS', 'Must not use static source/test string guards as runtime proof')
    refute_includes(source, 'verify_expected_strings', 'Must not verify static source declarations instead of live logs')
  end

  def test_reader_requires_two_attempts_and_unlocked_view
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      log = File.join(dir, 'logs', '02-test.log')
      File.write(log, File.read(log).sub('Click "Unlock" Button', 'Click "Other" Button'))
      report = build_sweep(dir, mini: true).evaluate
      refute report[:complete]
      refute check_passed?(report[:actions].fetch('proof-pack-share-reader'), 'reader_round_trip_observed')
    end
  end

  def test_dock_coordinate_click_requires_matching_lookup
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      log = File.join(dir, 'logs', '02-test.log')
      trace = <<~LOG
        Checking existence of `"Settings…" MenuItem`
            t =     1.11s Click "action:" MenuItem[0.50, 0.50]
            t =     1.12s Find: Elements matching predicate '"Settings…" IN identifiers'
      LOG
      File.write(log, File.read(log).sub('Click "Settings" MenuItem', trace))
      assert build_sweep(dir, mini: true).evaluate[:complete]
      File.write(log, File.read(log).sub('"Settings…" IN identifiers', '"Other" IN identifiers'))
      refute build_sweep(dir, mini: true).evaluate[:complete]
    end
  end

  def test_menu_bar_cannot_substitute_for_dock_routes
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      log = File.join(dir, 'logs', '02-test.log')
      File.write(log, File.read(log).gsub('DockItem', 'MenuBarItem'))
      report = build_sweep(dir, mini: true).evaluate
      refute report[:complete]
      refute check_passed?(report[:actions].fetch('dock-menu-keyboard'), 'dock_and_app_menu_observed')
    end
  end

  def test_off_box_run_refuses_and_preserves_existing_receipts
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      seed_existing_receipts(dir, 'existing-verified-receipt')

      sweep = build_sweep(dir, mini: false)
      err = assert_raises(SaneBooksCustomerUIActionSweep::SweepError) { sweep.run }
      assert_includes(err.message, 'Mac Mini')
      assert_existing_receipts_preserved(dir, 'existing-verified-receipt')
    end
  end

  def test_incomplete_run_on_mini_writes_gap_diagnostics_and_never_writes_or_overwrites_receipts
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, include_settings_relaunch: false)
      seed_existing_receipts(dir, 'pre-existing-receipt')

      sweep = build_sweep(dir, mini: true)
      err = assert_raises(SaneBooksCustomerUIActionSweep::SweepIncompleteError) { sweep.run }
      assert_includes(err.message, 'coverage gap(s)')
      assert_includes(err.message, 'no receipt written')

      assert_existing_receipts_preserved(dir, 'pre-existing-receipt')
      txt_reports = Dir.glob(File.join(dir, 'outputs', 'customer-ui', 'customer-ui-action-sweep-failed-*.txt'))
      json_reports = Dir.glob(File.join(dir, 'outputs', 'customer-ui', 'customer-ui-coverage-gaps-*.json'))
      assert_equal(1, txt_reports.length)
      assert_equal(1, json_reports.length)

      parsed_gaps = JSON.parse(File.read(json_reports.first))
      assert_equal(false, parsed_gaps['complete'])
      assert_operator(parsed_gaps['total_gap_count'], :>, 0)
    end
  end

  def test_reject_replayed_logs
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      old = Time.now - 86_400
      logs = Dir.glob(File.join(dir, 'logs', '*-test.log'))
      refute_empty logs
      logs.each { |path| File.utime(old, old, path) }
      r = build_sweep(dir, mini: true).evaluate
      refute r[:complete]
      assert r[:global_gaps].any? { |g| g.include?('Stale or invalid test log') }
    end
  end

  def test_complete_observed_logs_with_relaunch_and_distinct_pngs_write_valid_receipt
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)

      sweep = build_sweep(dir, mini: true)
      receipt = capture_io { sweep.run }
      assert_includes(receipt.first, 'Wrote .sane/customer_ui_action_receipt.json covering 5 action(s)')

      primary = File.join(dir, '.sane', 'customer_ui_action_receipt.json')
      mirror = File.join(dir, 'outputs', 'customer_ui_action_receipt.json')
      assert(File.file?(primary))
      assert(File.file?(mirror))
      assert_equal(File.read(primary), File.read(mirror))

      data = JSON.parse(File.read(primary))
      assert_equal('SaneBooks', data['app'])
      assert_equal('passed', data['status'])
      assert_equal('mini', data['host'])
      assert_equal(Digest::SHA256.file(File.join(dir, 'Tests', 'CustomerUIActions.yml')).hexdigest, data['manifest_sha256'])
      assert_equal('a' * 64, data['source_fingerprint'])
      assert_equal(5, data['tested_action_ids'].length)
      assert_equal(5, data['screenshots'].length)

      seen_hashes = {}
      data['screenshots'].each do |rel|
        abs = File.join(dir, rel)
        assert(File.file?(abs), "Missing durable screenshot #{rel}")
        dims = SaneBooksCustomerUIActionSweep::AttachmentManifestParser.read_image_dimensions(abs)
        assert_equal([120, 90], dims)
        sha = Digest::SHA256.file(abs).hexdigest
        refute(seen_hashes.key?(sha), "Duplicate screenshot bytes for #{rel}")
        seen_hashes[sha] = rel
      end

      manifest = YAML.safe_load(File.read(File.join(dir, 'Tests', 'CustomerUIActions.yml')), aliases: false)
      manifest['actions'].each do |action|
        id = action['id']
        res = data['action_results'].fetch(id)
        assert_equal('passed', res['status'])
        assert_equal('runtime_visual', res['proof_level'])
        assert_equal('established', res.dig('functional_state', 'status'))
        refute_empty(res['inputs'])
        refute_empty(res['output_assertions'])
        assert_equal(res['inputs'], res.dig('workflow', 'steps_completed'))
        refute_equal(action['steps'], res.dig('workflow', 'steps_completed'))
        assert_equal(action['steps'], res.dig('workflow', 'steps_covered'))

        ev_types = res['evidence'].map { |item| item['type'] }
        action['required_evidence_types'].each do |req_type|
          assert_includes(ev_types, req_type, "#{id} missing required evidence type #{req_type}")
        end

        res['evidence'].each do |item|
          next unless item['path']

          abs = File.join(dir, item['path'])
          assert(File.file?(abs), "#{id} evidence path missing: #{item['path']}")
          if File.extname(abs) == '.json'
            payload = JSON.parse(File.read(abs))
            refute_includes(%w[source_guard source_and_test_guard], payload['proof_type'])
            assert(payload['events'].is_a?(Array) && !payload['events'].empty?)
          end
        end

        runtime_ev = res['evidence'].find { |item| item['type'] == 'mini_runtime' }
        runtime_json = JSON.parse(File.read(File.join(dir, runtime_ev['path'])))
        if %w[ledger-classify-and-search discreet-settings-destructive].include?(id)
          assert_equal(true, runtime_json['relaunch_required'])
          assert_equal(true, runtime_json['relaunch_observed'])
        end
      end
    end
  end

  def test_missing_ledger_relaunch_blocks_receipt_even_when_edit_and_save_pass
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, include_ledger_relaunch: false)

      sweep = build_sweep(dir, mini: true)
      err = assert_raises(SaneBooksCustomerUIActionSweep::SweepIncompleteError) { sweep.run }
      assert_includes(err.message, 'ledger-classify-and-search')
      refute(File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))

      report = sweep.evaluate
      ledger = report[:actions].fetch('ledger-classify-and-search')
      assert(ledger[:relaunch_required])
      refute(ledger[:relaunch_observed])
      assert(check_passed?(ledger, 'edit_classification_and_save_observed'))
      refute(check_passed?(ledger, 'relaunch_classification_persistence_observed'))
    end
  end

  def test_missing_settings_relaunch_blocks_receipt_even_with_unit_persistence_test
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, include_settings_relaunch: false)

      sweep = build_sweep(dir, mini: true)
      assert_raises(SaneBooksCustomerUIActionSweep::SweepIncompleteError) { sweep.run }
      refute(File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))

      report = sweep.evaluate
      discreet = report[:actions].fetch('discreet-settings-destructive')
      assert(check_passed?(discreet, 'fixture_test_observed'))
      assert(check_passed?(discreet, 'settings_text_size_changed_observed'))
      refute(discreet[:relaunch_observed])
      refute(check_passed?(discreet, 'relaunch_text_size_persistence_observed'))
    end
  end

  def test_duplicate_screenshot_bytes_across_actions_fails_closed
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, duplicate_png_bytes: true)

      sweep = build_sweep(dir, mini: true)
      assert_raises(SaneBooksCustomerUIActionSweep::SweepIncompleteError) { sweep.run }
      refute(File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))

      report = sweep.evaluate
      all_gaps = report[:actions].values.flat_map { |a| a[:gaps] }
      assert(all_gaps.any? { |g| g.include?('identical screenshot bytes already used') }, all_gaps.inspect)
    end
  end

  def test_placeholder_small_png_and_failure_attachment_are_rejected
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, small_png_for_welcome: true, failure_attachment_for_dock: true)

      report = build_sweep(dir, mini: true).evaluate
      refute(report[:complete])
      welcome = report[:actions].fetch('welcome-import-ufvk-or-zashi')
      dock = report[:actions].fetch('dock-menu-keyboard')
      refute(check_passed?(welcome, 'screenshot_verified'))
      assert(welcome[:gaps].any? { |g| g.include?('below minimum 80x80') }, welcome[:gaps].inspect)
      refute(check_passed?(dock, 'screenshot_verified'))
      assert(dock[:gaps].any? { |g| g.include?('associated with a test failure') }, dock[:gaps].inspect)
    end
  end

  def test_forged_attachment_not_logged_by_test_and_path_traversal_are_rejected
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, forged_manifest_attachment: true, traversal_filename: true)

      report = build_sweep(dir, mini: true).evaluate
      refute(report[:complete])
      welcome = report[:actions].fetch('welcome-import-ufvk-or-zashi')
      dock = report[:actions].fetch('dock-menu-keyboard')
      assert(welcome[:gaps].any? { |g| g.include?('was not logged by') }, welcome[:gaps].inspect)
      assert(dock[:gaps].any? { |g| g.include?('unsafe exportedFileName') }, dock[:gaps].inspect)
    end
  end

  def test_failed_test_log_and_declaration_only_execution_evidence_fail_closed
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, ui_log_failed: true)
      decl_path = File.join(dir, 'outputs', 'customer-ui', 'decl.json')
      FileUtils.mkdir_p(File.dirname(decl_path))
      File.write(decl_path, JSON.generate('proof_type' => 'source_guard', 'actions' => {}))

      sweep = build_sweep(dir, mini: true, execution_evidence_path: decl_path)
      report = sweep.evaluate
      refute(report[:complete])
      assert(report[:global_gaps].any? { |g| g.include?('TEST SUCCEEDED') }, report[:global_gaps].inspect)
      assert(report[:global_gaps].any? { |g| g.include?('Declaration-only execution evidence rejected') }, report[:global_gaps].inspect)
    end
  end

  def test_auto_discovers_newest_outputs_verify_directory_when_logs_dir_absent
    with_fixture_workspace do |dir|
      older = File.join(dir, 'outputs', 'verify', '20261214T100000Z-old')
      newer = File.join(dir, 'outputs', 'verify', '20261214T211427Z-new')
      FileUtils.mkdir_p(older)
      File.write(File.join(older, '02-test.log'), "** TEST FAILED **\n")
      write_complete_live_logs(dir, logs_subdir: File.join('outputs', 'verify', '20261214T211427Z-new'))
      File.utime(Time.now - 120, Time.now - 120, older)
      File.utime(Time.now, Time.now, newer)

      report = build_sweep(dir, mini: true).evaluate
      assert_equal('outputs/verify/20261214T211427Z-new', report[:logs_dir])
      assert(report[:complete], report[:global_gaps].inspect)
    end
  end

  def test_cli_diagnose_never_writes_to_live_workspace
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir, ui_log_failed: true)
      scripts = File.join(dir, 'scripts')
      FileUtils.mkdir_p(scripts)
      FileUtils.cp(SWEEP_SCRIPT, scripts)
      output, _err, status = Open3.capture3(RbConfig.ruby, File.join(scripts, File.basename(SWEEP_SCRIPT)), '--diagnose', '--json', chdir: dir)
      refute status.success?
      report = JSON.parse(output)
      refute report.fetch('complete')
      refute File.exist?(File.join(dir, 'outputs/customer_ui_action_receipt.json'))
      refute File.exist?(File.join(dir, '.sane/customer_ui_action_receipt.json'))
    end
  end

  def test_unknown_manifest_action_fails_closed_without_writing_receipt
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      manifest_path = File.join(dir, 'Tests', 'CustomerUIActions.yml')
      manifest = YAML.safe_load(File.read(manifest_path), aliases: false)
      manifest['actions'] << {
        'id' => 'unmapped-new-action',
        'title' => 'New unmapped customer flow',
        'surfaces' => ['Settings'],
        'steps' => ['Do new thing'],
        'assertions' => ['Thing worked'],
        'evidence' => ['Live test'],
        'required_proof_level' => 'runtime_visual',
        'required_evidence_types' => %w[mini_runtime screenshot],
        'historical_failure_classes' => ['activation_noop'],
        'functional_state' => { 'description' => 'Active vault', 'setup_steps' => ['Launch app'] }
      }
      File.write(manifest_path, YAML.dump(manifest))

      sweep = build_sweep(dir, mini: true)
      assert_raises(SaneBooksCustomerUIActionSweep::SweepIncompleteError) { sweep.run }
      refute(File.exist?(File.join(dir, '.sane', 'customer_ui_action_receipt.json')))
      report = sweep.evaluate
      unmapped = report[:actions].fetch('unmapped-new-action')
      assert(unmapped[:gaps].any? { |g| g.include?('No observation verification rules defined') }, unmapped[:gaps].inspect)
    end
  end

  def test_symlink_screenshot_is_rejected
    with_fixture_workspace do |dir|
      write_complete_live_logs(dir)
      att_dir = File.join(dir, 'logs', 'attachments')
      real_png = File.join(dir, 'real-outside.png')
      File.binwrite(real_png, make_png(120, 90, 99))
      dock_png = File.join(att_dir, 'dock.png')
      FileUtils.rm_f(dock_png)
      File.symlink(real_png, dock_png)

      report = build_sweep(dir, mini: true).evaluate
      refute(report[:complete])
      dock = report[:actions].fetch('dock-menu-keyboard')
      refute(check_passed?(dock, 'screenshot_verified'))
      assert(dock[:gaps].any? { |g| g.include?('symlink') }, dock[:gaps].inspect)
    end
  end

  private

  def with_fixture_workspace
    Dir.mktmpdir('sanebooks-sweep-test-') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'Tests'))
      FileUtils.cp(MANIFEST_SRC, File.join(dir, 'Tests', 'CustomerUIActions.yml'))
      yield(dir)
    end
  end

  def build_sweep(dir, mini:, execution_evidence_path: nil)
    manifest_sha = Digest::SHA256.file(File.join(dir, 'Tests', 'CustomerUIActions.yml')).hexdigest
    SaneBooksCustomerUIActionSweep.new(
      project_root: dir,
      execution_evidence_path: execution_evidence_path,
      host_checker: -> { mini },
      contract_report_provider: -> { { 'manifest_sha256' => manifest_sha, 'source_fingerprint' => 'a' * 64 } }
    )
  end

  def seed_existing_receipts(dir, content)
    ['.sane/customer_ui_action_receipt.json', 'outputs/customer_ui_action_receipt.json'].each do |rel|
      path = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
  end

  def assert_existing_receipts_preserved(dir, expected)
    ['.sane/customer_ui_action_receipt.json', 'outputs/customer_ui_action_receipt.json'].each do |rel|
      assert_equal(expected, File.read(File.join(dir, rel)), "#{rel} must be preserved on failure")
    end
  end

  def check_passed?(action_report, name)
    chk = action_report[:checks].find { |c| c[:name] == name }
    chk && chk[:passed] == true
  end

  def make_png(width, height, seed_byte)
    "\x89PNG\r\n\x1A\n".b +
      [13].pack('N') + 'IHDR'.b +
      [width, height, 8, 2, 0, 0, 0].pack('NNCCCCC') +
      ("\0".b * 4) +
      [4].pack('N') + 'IDAT'.b + [seed_byte, seed_byte ^ 0x55, width & 0xFF, height & 0xFF].pack('C4') +
      ("\0".b * 4) +
      [0].pack('N') + 'IEND'.b + ("\0".b * 4)
  end

  def write_complete_live_logs(
    dir,
    logs_subdir: 'logs',
    include_ledger_relaunch: true,
    include_settings_relaunch: true,
    duplicate_png_bytes: false,
    small_png_for_welcome: false,
    failure_attachment_for_dock: false,
    forged_manifest_attachment: false,
    traversal_filename: false,
    ui_log_failed: false
  )
    logs_dir = File.join(dir, logs_subdir)
    att_dir = File.join(logs_dir, 'attachments')
    FileUtils.mkdir_p(att_dir)

    unit_log = <<~LOG
      /usr/bin/xcodebuild test -project SaneBooks.xcodeproj -scheme SaneBooks -resultBundlePath /Users/example/SaneApps/apps/SaneBooks/outputs/verify/run/01-test.xcresult
      ◇ Suite "AppModel safety and settings" started.
      ✔ Test settingsPersistAcrossModelRelaunch() passed after 0.002 seconds.
      ✔ Test ownerPDFExportWritesValidFileThenRecordsItsFileDigest() passed after 0.084 seconds.
      ✔ Suite "AppModel safety and settings" passed after 0.100 seconds.
      ◇ Suite "ViewingKeyValidator" started.
      ✔ Test rejectsBIP39Seed() passed after 0.001 seconds.
      ✔ Suite "ViewingKeyValidator" passed after 0.001 seconds.
      Test session results, code coverage, and logs:
      \t/Users/example/SaneApps/apps/SaneBooks/outputs/verify/run/01-test.xcresult

      ** TEST SUCCEEDED **
    LOG
    File.write(File.join(logs_dir, '01-test.log'), unit_log)

    ledger_relaunch_block = if include_ledger_relaunch
                              <<~BLOCK
                                    t =     4.20s Terminate com.saneapps.SaneBooks:41002
                                    t =     5.10s     Launch com.saneapps.SaneBooks
                                    t =     6.00s Checking existence of `"sanebooks.ledger.note-row" Any`
                                    t =     6.20s Checking existence of `"Income" StaticText`
                              BLOCK
                            else
                              ''
                            end

    settings_relaunch_block = if include_settings_relaunch
                                <<~BLOCK
                                      t =     5.20s Terminate com.saneapps.SaneBooks:41004
                                      t =     6.10s     Launch com.saneapps.SaneBooks
                                      t =     7.00s Checking existence of `"Extra Large" StaticText`
                                BLOCK
                              else
                                ''
                              end

    footer = ui_log_failed ? "** TEST FAILED **\n" : "** TEST SUCCEEDED **\n"

    ui_log = <<~LOG
      /usr/bin/xcodebuild test -project SaneBooks.xcodeproj -scheme SaneBooks -only-testing:SaneBooksUITests -resultBundlePath /Users/example/SaneApps/apps/SaneBooks/outputs/verify/run/02-test.xcresult
      Test Suite 'SaneBooksLaunchUITests' started at 2026-12-14 16:15:18.450.
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testWelcomeImportEndToEnd]' started.
          t =     0.10s     Launch com.saneapps.SaneBooks
          t =     1.00s Checking existence of `"ZecBooks" StaticText`
          t =     1.20s Click "Import Viewing Key" Button
          t =     1.60s Checking existence of `"Import from Zashi / Zodl…" Button`
          t =     2.00s Type text "abandon abandon seed phrase" into "sanebooks.import.key-field" TextField
          t =     2.40s Checking existence of `"That looks like a seed phrase" StaticText`
          t =     3.00s Type text "uview1validviewingkey" into "sanebooks.import.key-field" TextField
          t =     3.50s Click "Continue" Button
          t =     4.10s Checking existence of `"sanebooks.vault.name" StaticText`
          t =     4.50s Added attachment named 'SaneBooks-welcome-import'
          t =     4.60s Terminate com.saneapps.SaneBooks:41001
          t =     5.00s     Terminate com.saneapps.SaneBooks:0
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testWelcomeImportEndToEnd]' passed (5.100 seconds).
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testLedgerClassifyAndRelaunch]' started.
          t =     0.10s     Launch com.saneapps.SaneBooks
          t =     1.00s Checking existence of `"sanebooks.nav.vault" Button`
          t =     1.40s Click "sanebooks.filter.search" TextField
          t =     1.80s Type text "Consulting" into "sanebooks.filter.search" TextField
          t =     2.20s Click "sanebooks.ledger.note-row" Other
          t =     2.80s Click "sanebooks.detail.classification" PopUpButton
          t =     3.10s Click "Income" MenuItem
          t =     3.50s Click "Save" Button
      #{ledger_relaunch_block.lines.map { |l| "    #{l}" }.join.chomp}
          t =     6.50s Added attachment named 'SaneBooks-ledger-relaunch'
          t =     6.60s Terminate com.saneapps.SaneBooks:41009
          t =     7.00s     Terminate com.saneapps.SaneBooks:0
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testLedgerClassifyAndRelaunch]' passed (7.100 seconds).
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testProofPackShareAndReaderRoundTrip]' started.
          t =     0.10s     Launch com.saneapps.SaneBooks
          t =     1.00s Checking existence of `"New Proof Pack" StaticText`
          t =     1.50s Checking existence of `"Disclosure audit" StaticText`
          t =     2.00s Type text "correct-horse-battery" into "Password" SecureTextField
          t =     2.50s Click "Save File…" Button
          t =     3.10s Click "Open Proof Pack Reader" Button
          t =     3.20s Type text "deliberately-wrong" into "Password" SecureTextField
          t =     3.40s Click "Unlock" Button
          t =     3.60s Type text "correct-horse-battery" into "Password" SecureTextField
          t =     4.00s Click "Unlock" Button
          t =     4.50s Checking existence of `"sanebooks.reader.row" Other`
          t =     4.90s Added attachment named 'SaneBooks-reader-unlocked'
          t =     5.00s Terminate com.saneapps.SaneBooks:41003
          t =     5.40s     Terminate com.saneapps.SaneBooks:0
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testProofPackShareAndReaderRoundTrip]' passed (5.500 seconds).
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testDiscreetSettingsRelaunchAndRemoveVault]' started.
          t =     0.10s     Launch com.saneapps.SaneBooks
          t =     1.20s Click "sanebooks.privacy.discreet-mode" Button
          t =     1.60s Checking existence of `"sanebooks.amount.masked" StaticText`
          t =     2.10s Type ',' key with modifiers '⌘' (0x10)
          t =     2.70s Click "Extra Large" Button
      #{settings_relaunch_block.lines.map { |l| "    #{l}" }.join.chomp}
          t =     7.40s Click "Remove Vault" Button
          t =     7.80s Click "Confirm" Button
          t =     8.20s Checking existence of `"Import Viewing Key" Button`
          t =     8.60s Added attachment named 'SaneBooks-discreet-settings'
          t =     8.70s Terminate com.saneapps.SaneBooks:41010
          t =     9.10s     Terminate com.saneapps.SaneBooks:0
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testDiscreetSettingsRelaunchAndRemoveVault]' passed (9.200 seconds).
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testDockMenuAndKeyboardShortcuts]' started.
          t =     0.10s     Launch com.saneapps.SaneBooks
          t =     1.00s Right click "ZecBooks" DockItem
          t =     1.10s Click "Settings" MenuItem
          t =     1.20s Get number of matches for: Elements matching type Window
          t =     1.30s Right-click "ZecBooks" DockItem
          t =     1.40s Click "New Proof Pack" MenuItem
          t =     1.50s Get number of matches for: Elements matching type Window
          t =     1.60s Right-click "ZecBooks" DockItem
          t =     1.70s Click "Open Proof Pack" MenuItem
          t =     1.80s Get number of matches for: Elements matching type Window
          t =     1.90s Right-click "ZecBooks" DockItem
          t =     2.00s Click "Import Viewing Key" MenuItem
          t =     2.10s Get number of matches for: Elements matching type Window
          t =     2.40s Type 'n' key with modifiers '⌘' (0x10)
          t =     2.70s Checking existence of `"New Proof Pack" StaticText`
          t =     3.00s Type 'i' key with modifiers '⌘' (0x10)
          t =     3.30s Checking existence of `"Import from Zashi / Zodl…" Button`
          t =     3.60s Type 'o' key with modifiers '⌘' (0x10)
          t =     3.90s Checking existence of `"Choose File…" Button`
          t =     4.20s Added attachment named 'SaneBooks-dock-keyboard'
          t =     4.30s Terminate com.saneapps.SaneBooks:41005
          t =     4.70s     Terminate com.saneapps.SaneBooks:0
      Test Case '-[SaneBooksUITests.SaneBooksLaunchUITests testDockMenuAndKeyboardShortcuts]' passed (4.800 seconds).
      Test Suite 'SaneBooksLaunchUITests' passed at 2026-12-14 16:16:50.101.
      Test session results, code coverage, and logs:
      \t/Users/example/SaneApps/apps/SaneBooks/outputs/verify/run/02-test.xcresult

      #{footer}
    LOG
    File.write(File.join(logs_dir, '02-test.log'), ui_log)

    files = [
      ['welcome.png', small_png_for_welcome ? [32, 32] : [120, 90], 11,
       'SaneBooksLaunchUITests/testWelcomeImportEndToEnd()',
       forged_manifest_attachment ? 'SaneBooks-forged-name_0_AAAA.png' : 'SaneBooks-welcome-import_0_AAAA.png',
       false],
      ['ledger.png', [120, 90], duplicate_png_bytes ? 11 : 22,
       'SaneBooksLaunchUITests/testLedgerClassifyAndRelaunch()',
       'SaneBooks-ledger-relaunch_0_BBBB.png',
       false],
      ['reader.png', [120, 90], 33,
       'SaneBooksLaunchUITests/testProofPackShareAndReaderRoundTrip()',
       'SaneBooks-reader-unlocked_0_CCCC.png',
       false],
      ['discreet.png', [120, 90], 44,
       'SaneBooksLaunchUITests/testDiscreetSettingsRelaunchAndRemoveVault()',
       'SaneBooks-discreet-settings_0_DDDD.png',
       false],
      [traversal_filename ? '../escape.png' : 'dock.png', [120, 90], 55,
       'SaneBooksLaunchUITests/testDockMenuAndKeyboardShortcuts()',
       'SaneBooks-dock-keyboard_0_EEEE.png',
       failure_attachment_for_dock]
    ]

    manifest_entries = files.map do |fname, (w, h), seed, test_id, suggested, is_failure|
      unless fname.include?('..')
        File.binwrite(File.join(att_dir, fname), make_png(w, h, seed))
      end
      {
        'testIdentifier' => test_id,
        'attachments' => [
          {
            'deviceName' => 'My Mac',
            'exportedFileName' => fname,
            'isAssociatedWithFailure' => is_failure,
            'suggestedHumanReadableName' => suggested,
            'timestamp' => 1797283000.0
          }
        ]
      }
    end
    File.write(File.join(att_dir, 'manifest.json'), JSON.pretty_generate(manifest_entries) + "\n")
  end
end
