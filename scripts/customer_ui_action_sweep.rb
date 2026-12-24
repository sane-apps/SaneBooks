#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'socket'
require 'time'
require 'yaml'

# Mini-first customer UI action sweep for SaneBooks.
#
# Consumes real live xcresult xcodebuild test logs (e.g. logs/01-test.log,
# logs/02-test.log) and exported xcresult attachment manifests
# (logs/attachments/manifest.json). Never trusts historical screenshot paths,
# static source/test string declarations, skipped tests, or single-launch runs
# for actions that require relaunch persistence.
#
# Fails closed without writing or overwriting customer UI receipts whenever any
# manifest action has unobserved steps, missing relaunch proof, failed tests,
# or missing/invalid/reused screenshots.
class SaneBooksCustomerUIActionSweep
  class SweepError < StandardError; end
  class SweepIncompleteError < SweepError; end

  PROJECT_ROOT = File.expand_path('..', __dir__)
  APP_NAME = 'SaneBooks'
  BUNDLE_ID = 'com.saneapps.SaneBooks'
  MIN_SCREENSHOT_WIDTH = 80
  MIN_SCREENSHOT_HEIGHT = 80
  IMAGE_EXTENSIONS = %w[.png .jpg .jpeg].freeze
  PROOF_TYPE = 'observed_xcresult_ui_runtime'

  # Parses real xcodebuild/xcresult test logs (both XCTest UI traces and Swift
  # Testing unit logs) into structured observed test records.
  class TestLogParser
    XCTEST_START_RE = /\ATest Case '-\[([^\s\]]+)\s+([^\s\]]+)\]' started\.\s*\z/
    XCTEST_END_RE = /\ATest Case '-\[([^\s\]]+)\s+([^\s\]]+)\]' (passed|failed|skipped) \(([0-9.]+) seconds\)\.\s*\z/
    XCTEST_SKIP_RE = /-\[([^\s\]]+)\s+([^\s\]]+)\]\s*:\s*Test skipped\s*-\s*(.+)\z/
    XCTEST_EVENT_RE = /\A\s+t\s*=\s*([0-9.]+)s\s+(.+?)\s*\z/
    XCRESULT_FLAG_RE = /-resultBundlePath\s+(\S+\.xcresult)/
    XCRESULT_SUMMARY_RE = /\A\s+(\/\S+\.xcresult)\s*\z/

    SWIFT_SUITE_START_RE = /◇\s+Suite "([^"]+)" started\./
    SWIFT_SUITE_PASS_RE = /✔\s+Suite "([^"]+)" passed after ([0-9.]+) seconds\./
    SWIFT_SUITE_FAIL_RE = /✘\s+Suite "([^"]+)" failed/
    SWIFT_SUITE_SKIP_RE = /➜\s+Suite "([^"]+)" skipped\./
    SWIFT_TEST_PASS_RE = /✔\s+Test ([^\s]+)(?: with \d+ test cases?)? passed after ([0-9.]+) seconds\./
    SWIFT_TEST_FAIL_RE = /✘\s+Test ([^\s]+).*failed/
    SWIFT_TEST_SKIP_RE = /➜\s+Test ([^\s]+).*skipped\./

    def self.parse_directory(logs_dir, project_root:)
      log_files = Dir.glob(File.join(logs_dir, '*-test.log')).select { |path| regular_non_symlink?(path) }.sort
      if log_files.empty?
        log_files = Dir.glob(File.join(logs_dir, '*.log')).select { |path| regular_non_symlink?(path) }.sort
      end

      parsed_logs = log_files.map { |path| parse_file(path, project_root: project_root) }
      ui_tests = {}
      unit_tests = {}
      xcresult_bundles = []

      parsed_logs.each do |log|
        xcresult_bundles.concat(log[:xcresult_bundles])
        log[:xctest_cases].each do |identifier, record|
          if ui_test_record?(record)
            ui_tests[identifier] = record
          else
            unit_tests[identifier] = record
          end
        end
        log[:swift_tests].each do |identifier, record|
          unit_tests[identifier] = record
        end
      end

      {
        logs_dir: logs_dir,
        log_files: parsed_logs,
        xcresult_bundles: xcresult_bundles.uniq,
        ui_tests: ui_tests,
        unit_tests: unit_tests
      }
    end

    def self.parse_file(path, project_root:)
      raw = File.read(path, encoding: Encoding::UTF_8, invalid: :replace, undef: :replace)
      rel_path = relative_path(path, project_root)
      xcresult_bundles = []
      xctest_cases = {}
      swift_tests = {}
      current_xctest = nil
      current_suite = nil
      saw_succeeded = false
      saw_failed = false
      awaiting_xcresult_path = false

      raw.each_line do |line|
        stripped = line.chomp

        saw_succeeded = true if stripped.include?('** TEST SUCCEEDED **')
        saw_failed = true if stripped.include?('** TEST FAILED **')

        if (m = stripped.match(XCRESULT_FLAG_RE))
          xcresult_bundles << m[1]
        end

        if stripped.include?('Test session results, code coverage, and logs:')
          awaiting_xcresult_path = true
          next
        elsif awaiting_xcresult_path
          if (m = stripped.match(XCRESULT_SUMMARY_RE))
            xcresult_bundles << m[1]
          end
          awaiting_xcresult_path = false
        end

        if (m = stripped.match(XCTEST_START_RE))
          module_and_class = m[1]
          method_name = m[2]
          short_class = module_and_class.split('.').last
          identifier = "#{short_class}/#{method_name}()"
          current_xctest = {
            identifier: identifier,
            full_name: "#{module_and_class}/#{method_name}",
            target_class: module_and_class,
            method_name: method_name,
            status: 'incomplete',
            duration_seconds: nil,
            log_path: rel_path,
            skip_reason: nil,
            failure_messages: [],
            events: [],
            attachments_logged: []
          }
          xctest_cases[identifier] = current_xctest
          next
        end

        if current_xctest
          if (m = stripped.match(XCTEST_END_RE))
            end_class = m[1].split('.').last
            end_id = "#{end_class}/#{m[2]}()"
            if end_id == current_xctest[:identifier]
              current_xctest[:status] = m[3]
              current_xctest[:duration_seconds] = m[4].to_f
              finalize_xctest_record!(current_xctest)
              current_xctest = nil
              next
            end
          elsif (m = stripped.match(XCTEST_SKIP_RE))
            current_xctest[:skip_reason] = m[3].strip
            next
          elsif (m = stripped.match(XCTEST_EVENT_RE))
            event = build_xctest_event(m[1].to_f, m[2])
            current_xctest[:events] << event
            if event[:kind] == 'attachment' && event[:attachment_name]
              current_xctest[:attachments_logged] << event[:attachment_name]
            end
            next
          elsif stripped.match?(/\b(XCTAssert\w* failed|Assertion Failure|failed - )\b/)
            current_xctest[:failure_messages] << stripped.strip
            next
          end
        end

        if (m = stripped.match(SWIFT_SUITE_START_RE))
          current_suite = m[1]
        elsif stripped.match?(SWIFT_SUITE_PASS_RE) || stripped.match?(SWIFT_SUITE_FAIL_RE) || stripped.match?(SWIFT_SUITE_SKIP_RE)
          current_suite = nil
        elsif (m = stripped.match(SWIFT_TEST_PASS_RE))
          test_name = m[1]
          swift_tests[test_name] = {
            identifier: test_name,
            suite: current_suite,
            status: 'passed',
            duration_seconds: m[2].to_f,
            log_path: rel_path
          }
        elsif (m = stripped.match(SWIFT_TEST_FAIL_RE))
          test_name = m[1]
          swift_tests[test_name] = {
            identifier: test_name,
            suite: current_suite,
            status: 'failed',
            duration_seconds: nil,
            log_path: rel_path
          }
        elsif (m = stripped.match(SWIFT_TEST_SKIP_RE))
          test_name = m[1]
          swift_tests[test_name] = {
            identifier: test_name,
            suite: current_suite,
            status: 'skipped',
            duration_seconds: nil,
            log_path: rel_path
          }
        end
      end

      xctest_cases.each_value { |record| finalize_xctest_record!(record) unless record.key?(:launch_count) }

      {
        path: rel_path,
        absolute_path: path,
        succeeded: saw_succeeded && !saw_failed,
        failed: saw_failed,
        xcresult_bundles: xcresult_bundles.uniq,
        xctest_cases: xctest_cases,
        swift_tests: swift_tests
      }
    end

    def self.build_xctest_event(timestamp, body)
      kind =
        if body.start_with?('Launch ')
          'launch'
        elsif body.start_with?('Terminate ')
          'terminate'
        elsif body.match?(/\A(Click|Double-click|Right[- ]click|Tap|Press)\b/)
          'click'
        elsif body.match?(/\A(Type |Paste\b)/)
          'type'
        elsif body.match?(/\A(Swipe|Scroll|Adjust)\b/)
          'gesture'
        elsif body.start_with?('Added attachment named ')
          'attachment'
        elsif body.match?(/\A(Checking |Waiting |Find the )/)
          'check'
        else
          'other'
        end

      event = { t: timestamp, kind: kind, detail: body }
      if kind == 'attachment' && (m = body.match(/Added attachment named '([^']+)'/))
        event[:attachment_name] = m[1]
      elsif kind == 'terminate' && (m = body.match(/Terminate\s+\S+:(\d+)/))
        event[:pid] = m[1].to_i
      elsif kind == 'type' && (m = body.match(/Type '([^']+)' key with modifiers '([^']*)'/))
        event[:key] = m[1]
        event[:modifiers] = m[2]
      end
      event
    end

    def self.finalize_xctest_record!(record)
      events = record[:events]
      launches = events.each_index.select { |idx| events[idx][:kind] == 'launch' }
      real_terminations = events.each_index.select do |idx|
        events[idx][:kind] == 'terminate' && events[idx][:pid].to_i.positive?
      end

      relaunch_indices = []
      real_terminations.each do |term_idx|
        next_launch = launches.find { |launch_idx| launch_idx > term_idx }
        relaunch_indices << { terminate_index: term_idx, relaunch_index: next_launch } if next_launch
      end

      record[:launch_count] = launches.length
      record[:real_terminate_count] = real_terminations.length
      record[:relaunch_transitions] = relaunch_indices
      record[:relaunch_observed] = !relaunch_indices.empty?
      record[:interactive_event_count] = events.count { |ev| %w[click type gesture].include?(ev[:kind]) }
    end

    def self.ui_test_record?(record)
      record[:target_class].to_s.include?('UITests') ||
        record[:events].any? { |ev| ev[:kind] == 'launch' || ev[:kind] == 'attachment' }
    end

    def self.regular_non_symlink?(path)
      stat = File.lstat(path)
      stat.file? && !stat.symlink?
    rescue StandardError
      false
    end

    def self.relative_path(path, root)
      expanded = File.expand_path(path)
      expanded_root = File.expand_path(root)
      expanded.start_with?("#{expanded_root}/") ? expanded.delete_prefix("#{expanded_root}/") : expanded
    end
  end

  # Parses exported xcresulttool attachment manifest.json and validates image
  # existence, non-symlink safety, PNG/JPEG dimensions, and SHA-256 digests.
  class AttachmentManifestParser
    def self.parse(manifest_path, project_root:)
      unless File.exist?(manifest_path)
        return {
          ok: false,
          manifest_path: TestLogParser.relative_path(manifest_path, project_root),
          error: "Missing xcresult attachment manifest: #{TestLogParser.relative_path(manifest_path, project_root)}",
          entries: [],
          attachments_by_test: {}
        }
      end

      stat = File.lstat(manifest_path)
      unless stat.file? && !stat.symlink?
        return {
          ok: false,
          manifest_path: TestLogParser.relative_path(manifest_path, project_root),
          error: "Attachment manifest must be a regular non-symlink file: #{manifest_path}",
          entries: [],
          attachments_by_test: {}
        }
      end

      raw = JSON.parse(File.read(manifest_path, encoding: Encoding::UTF_8))
      unless raw.is_a?(Array)
        return {
          ok: false,
          manifest_path: TestLogParser.relative_path(manifest_path, project_root),
          error: 'Attachment manifest JSON must be an array of test attachment entries',
          entries: [],
          attachments_by_test: {}
        }
      end

      attachments_dir = File.dirname(File.expand_path(manifest_path))
      attachments_by_test = Hash.new { |h, k| h[k] = [] }
      all_attachments = []

      raw.each do |entry|
        next unless entry.is_a?(Hash)

        test_id = entry['testIdentifier'].to_s.strip
        next if test_id.empty?

        Array(entry['attachments']).each do |att|
          next unless att.is_a?(Hash)

          record = build_attachment_record(
            test_id: test_id,
            att: att,
            attachments_dir: attachments_dir,
            project_root: project_root
          )
          attachments_by_test[test_id] << record
          all_attachments << record
        end
      end

      {
        ok: true,
        manifest_path: TestLogParser.relative_path(manifest_path, project_root),
        absolute_manifest_path: File.expand_path(manifest_path),
        attachments_dir: attachments_dir,
        entries: all_attachments,
        attachments_by_test: attachments_by_test
      }
    rescue JSON::ParserError => e
      {
        ok: false,
        manifest_path: TestLogParser.relative_path(manifest_path, project_root),
        error: "Invalid JSON in attachment manifest: #{e.message}",
        entries: [],
        attachments_by_test: {}
      }
    end

    def self.build_attachment_record(test_id:, att:, attachments_dir:, project_root:)
      exported = att['exportedFileName'].to_s.strip
      suggested = att['suggestedHumanReadableName'].to_s.strip
      logical_name = suggested.sub(/_\d+_[0-9A-Fa-f-]+\.[A-Za-z0-9]+\z/, '')
      failure_associated = att['isAssociatedWithFailure'] == true

      safe_filename = !exported.empty? &&
                      exported == File.basename(exported) &&
                      !exported.include?('..')
      full_path = safe_filename ? File.join(attachments_dir, exported) : nil

      issues = []
      issues << 'attachment is associated with a test failure' if failure_associated
      issues << "unsafe exportedFileName #{exported.inspect}" unless safe_filename

      exists = false
      dimensions = nil
      sha256 = nil

      if safe_filename && full_path
        if File.exist?(full_path)
          lstat = File.lstat(full_path)
          if lstat.symlink? || !lstat.file?
            issues << "attachment file is a symlink or non-regular file: #{exported}"
          else
            exists = true
            ext = File.extname(full_path).downcase
            unless IMAGE_EXTENSIONS.include?(ext)
              issues << "unsupported image extension #{ext.inspect}"
            else
              dimensions = read_image_dimensions(full_path)
              if dimensions.nil?
                issues << "could not read image dimensions for #{exported}"
              elsif dimensions[0] < MIN_SCREENSHOT_WIDTH || dimensions[1] < MIN_SCREENSHOT_HEIGHT
                issues << "image dimensions #{dimensions[0]}x#{dimensions[1]} below minimum #{MIN_SCREENSHOT_WIDTH}x#{MIN_SCREENSHOT_HEIGHT}"
              end
            end
            sha256 = Digest::SHA256.file(full_path).hexdigest
          end
        else
          issues << "exported attachment file missing on disk: #{TestLogParser.relative_path(full_path, project_root)}"
        end
      end

      {
        test_identifier: test_id,
        exported_file_name: exported,
        suggested_name: suggested,
        logical_name: logical_name,
        is_associated_with_failure: failure_associated,
        device_name: att['deviceName'].to_s,
        timestamp: att['timestamp'],
        absolute_path: full_path,
        relative_path: full_path ? TestLogParser.relative_path(full_path, project_root) : nil,
        exists: exists,
        dimensions: dimensions,
        sha256: sha256,
        valid: issues.empty?,
        issues: issues
      }
    end

    def self.read_image_dimensions(path)
      data = File.binread(path)
      return nil if data.bytesize < 24

      if data.start_with?("\x89PNG\r\n\x1A\n".b)
        width, height = data.byteslice(16, 8).unpack('NN')
        return [width, height] if width&.positive? && height&.positive?
      elsif data.start_with?("\xFF\xD8".b)
        return read_jpeg_dimensions(data)
      end

      nil
    rescue StandardError
      nil
    end

    def self.read_jpeg_dimensions(data)
      offset = 2
      while offset + 9 <= data.bytesize
        break unless data.getbyte(offset) == 0xFF

        marker = data.getbyte(offset + 1)
        offset += 2
        next if marker == 0xFF
        break if marker == 0xD9 || marker == 0xDA

        length = data.byteslice(offset, 2).unpack1('n')
        break if length.nil? || length < 2 || offset + length > data.bytesize

        if [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF].include?(marker)
          height, width = data.byteslice(offset + 3, 4).unpack('nn')
          return [width, height] if width&.positive? && height&.positive?
        end
        offset += length
      end
      nil
    end
  end

  def initialize(
    project_root: PROJECT_ROOT,
    logs_dir: nil,
    manifest_path: nil,
    output_dir: nil,
    receipt_path: nil,
    mirror_receipt_path: nil,
    execution_evidence_path: nil,
    diagnose_only: false,
    json_output: false,
    host_checker: nil,
    contract_report_provider: nil
  )
    @project_root = File.expand_path(project_root)
    @logs_dir = logs_dir ? File.expand_path(logs_dir, @project_root) : nil
    @manifest_path = manifest_path ? File.expand_path(manifest_path, @project_root) : File.join(@project_root, 'Tests', 'CustomerUIActions.yml')
    @output_dir = output_dir ? File.expand_path(output_dir, @project_root) : File.join(@project_root, 'outputs', 'customer-ui')
    @receipt_path = receipt_path ? File.expand_path(receipt_path, @project_root) : File.join(@project_root, '.sane', 'customer_ui_action_receipt.json')
    @mirror_receipt_path = mirror_receipt_path ? File.expand_path(mirror_receipt_path, @project_root) : File.join(@project_root, 'outputs', 'customer_ui_action_receipt.json')
    @sanemaster_path = File.join(@project_root, 'scripts', 'SaneMaster.rb')
    @execution_evidence_path = execution_evidence_path ? File.expand_path(execution_evidence_path, @project_root) : nil
    @diagnose_only = diagnose_only
    @json_output = json_output
    @host_checker = host_checker
    @contract_report_provider = contract_report_provider
    @timestamp = Time.now.utc.strftime('%Y%m%dT%H%M%SZ')
    @artifact_dir = File.join(@output_dir, @timestamp)
  end

  def run
    if @diagnose_only
      report = evaluate
      emit_diagnostic_output(report)
      raise SweepIncompleteError, build_incomplete_summary(report) unless report[:complete]

      return report
    end

    raise SweepError, 'customer_ui_action_sweep must run on the Mac Mini.' unless mini_host?

    report = evaluate
    unless report[:complete]
      failure_txt, gap_json = write_failure_diagnostics(report)
      summary = build_incomplete_summary(report, failure_txt: failure_txt, gap_json: gap_json)
      raise SweepIncompleteError, summary
    end

    receipt = persist_verified_receipt!(report)
    if @json_output
      puts JSON.pretty_generate(report.merge(receipt_written: true, receipt_path: relative(@receipt_path)))
    else
      puts "Wrote #{relative(@receipt_path)} covering #{report[:action_ids].length} action(s) from observed live xcresult logs."
    end
    receipt
  end

  def evaluate
    manifest = load_manifest
    actions = Array(manifest['actions']).reject { |action| action['release_required'] == false }
    action_ids = actions.map { |action| action['id'].to_s.strip }.reject(&:empty?)

    global_gaps = []
    resolved_logs_dir = resolve_logs_dir
    if resolved_logs_dir.nil? || !File.directory?(resolved_logs_dir)
      global_gaps << 'Missing live xcresult test logs directory (expected logs/ or outputs/verify/<run>/)'
      parsed_logs = { logs_dir: nil, log_files: [], xcresult_bundles: [], ui_tests: {}, unit_tests: {} }
      attachment_manifest = { ok: false, manifest_path: nil, error: 'Attachment manifest unavailable without logs directory', entries: [], attachments_by_test: {} }
    else
      parsed_logs = TestLogParser.parse_directory(resolved_logs_dir, project_root: @project_root)
      attachment_manifest_path = File.join(resolved_logs_dir, 'attachments', 'manifest.json')
      attachment_manifest = AttachmentManifestParser.parse(attachment_manifest_path, project_root: @project_root)
    end

    execution_evidence = load_execution_evidence(global_gaps)

    if parsed_logs[:log_files].empty?
      global_gaps << "No test log files found in #{resolved_logs_dir ? relative(resolved_logs_dir) : 'logs/'}"
    end
    if parsed_logs[:ui_tests].empty?
      global_gaps << 'No XCTest UI test cases observed in live test logs'
    end
    source_files = Dir.glob(File.join(@project_root, '{SaneBooks,SaneBooksUITests,SaneBooksPackage/Sources,Tests}', '**', '*.{swift,yml}'))
    newest_source = source_files.map { |path| File.mtime(path) }.max
    parsed_logs[:log_files].each do |log|
      path = File.expand_path(log.fetch(:path), @project_root)
      timestamp = File.mtime(path)
      if File.symlink?(path) || timestamp < Time.now - 43_200 || timestamp > Time.now + 300
        global_gaps << "Stale or invalid test log: #{log[:path]}"
      elsif newest_source && newest_source > timestamp
        global_gaps << "Source changed after verification: #{log[:path]}"
      end
      if log[:failed] || !log[:succeeded]
        global_gaps << "Test log did not report ** TEST SUCCEEDED **: #{log[:path]}"
      end
    end
    failed_ui = parsed_logs[:ui_tests].values.select { |t| t[:status] == 'failed' || t[:status] == 'incomplete' }
    unless failed_ui.empty?
      global_gaps << "Failed or incomplete UI test(s): #{failed_ui.map { |t| t[:identifier] }.sort.join(', ')}"
    end
    failed_unit = parsed_logs[:unit_tests].values.select { |t| t[:status] == 'failed' }
    unless failed_unit.empty?
      global_gaps << "Failed unit test(s): #{failed_unit.map { |t| t[:identifier] }.sort.join(', ')}"
    end
    unless attachment_manifest[:ok]
      global_gaps << attachment_manifest[:error]
    end

    used_screenshot_paths = {}
    used_screenshot_hashes = {}
    action_reports = {}

    actions.each do |action|
      action_id = action['id'].to_s.strip
      action_reports[action_id] = evaluate_action(
        action: action,
        parsed_logs: parsed_logs,
        attachment_manifest: attachment_manifest,
        execution_evidence: execution_evidence,
        used_screenshot_paths: used_screenshot_paths,
        used_screenshot_hashes: used_screenshot_hashes
      )
    end

    incomplete_actions = action_reports.select { |_id, rep| !rep[:complete] }.keys
    total_gaps = global_gaps.length + action_reports.values.sum { |rep| rep[:gaps].length }

    {
      app: APP_NAME,
      evaluated_at: Time.now.utc.iso8601,
      host: Socket.gethostname.to_s,
      mini_host: mini_host?,
      manifest_path: relative(@manifest_path),
      logs_dir: resolved_logs_dir ? relative(resolved_logs_dir) : nil,
      attachment_manifest_path: attachment_manifest[:manifest_path],
      xcresult_bundles: parsed_logs[:xcresult_bundles],
      log_files: parsed_logs[:log_files].map { |l| { path: l[:path], succeeded: l[:succeeded], ui_test_count: l[:xctest_cases].length, swift_test_count: l[:swift_tests].length } },
      action_ids: action_ids,
      complete: global_gaps.empty? && incomplete_actions.empty?,
      incomplete_action_ids: incomplete_actions,
      total_gap_count: total_gaps,
      global_gaps: global_gaps,
      actions: action_reports,
      parsed_logs: parsed_logs,
      attachment_manifest: attachment_manifest
    }
  end

  private

  def mini_host?
    return @host_checker.call if @host_checker

    host = Socket.gethostname.to_s.downcase
    return true if host.include?('mini')

    return false unless RUBY_PLATFORM.include?('darwin')

    computer_name, status = Open3.capture2('/usr/sbin/scutil', '--get', 'ComputerName')
    status.success? && computer_name.to_s.downcase.include?('mac mini')
  rescue StandardError
    false
  end

  def load_manifest
    raise SweepError, "Missing customer UI manifest: #{relative(@manifest_path)}" unless File.file?(@manifest_path)

    manifest = YAML.safe_load(File.read(@manifest_path), aliases: false) || {}
    raise SweepError, "Manifest #{relative(@manifest_path)} has no actions" if Array(manifest['actions']).empty?

    manifest
  end

  def resolve_logs_dir
    return @logs_dir if @logs_dir

    env_dir = ENV['SANEBOOKS_SWEEP_LOGS_DIR'].to_s.strip
    return File.expand_path(env_dir, @project_root) unless env_dir.empty?

    staging_logs = File.join(@project_root, 'logs')
    return staging_logs if dir_has_live_artifacts?(staging_logs)

    verify_root = File.join(@project_root, 'outputs', 'verify')
    return nil unless File.directory?(verify_root)

    candidates = Dir.glob(File.join(verify_root, '*'))
                    .select { |dir| File.directory?(dir) && dir_has_live_artifacts?(dir) }
                    .sort_by { |dir| File.mtime(dir) }
    candidates.last
  end

  def dir_has_live_artifacts?(dir)
    return false unless File.directory?(dir)

    !Dir.glob(File.join(dir, '*-test.log')).empty? ||
      File.file?(File.join(dir, 'attachments', 'manifest.json'))
  end

  def load_execution_evidence(global_gaps)
    return nil unless @execution_evidence_path

    unless File.exist?(@execution_evidence_path)
      global_gaps << "Execution evidence file not found: #{relative(@execution_evidence_path)}"
      return nil
    end

    lstat = File.lstat(@execution_evidence_path)
    unless lstat.file? && !lstat.symlink?
      global_gaps << "Execution evidence must be a regular non-symlink file: #{relative(@execution_evidence_path)}"
      return nil
    end

    payload = JSON.parse(File.read(@execution_evidence_path, encoding: Encoding::UTF_8))
    unless payload.is_a?(Hash)
      global_gaps << "Execution evidence must be a JSON object: #{relative(@execution_evidence_path)}"
      return nil
    end

    if declaration_only_payload?(payload)
      global_gaps << "Declaration-only execution evidence rejected: #{relative(@execution_evidence_path)}; real observed actions required"
      return nil
    end

    payload
  rescue JSON::ParserError => e
    global_gaps << "Invalid JSON in execution evidence #{relative(@execution_evidence_path)}: #{e.message}"
    nil
  end

  def declaration_only_payload?(payload)
    return true if %w[source_guard source_and_test_guard].include?(payload['proof_type'].to_s)

    video_plan = payload.key?('action_id') && payload['steps'].is_a?(Array) &&
                 (payload.keys - %w[runner action_id inputs steps note]).empty?
    return true if video_plan

    rows = payload['actions']
    batch_plan = rows.is_a?(Array) && rows.any? && rows.all? do |row|
      row.is_a?(Hash) && row.key?('id') && row.key?('expected_outputs') &&
        (row.keys - %w[id surfaces inputs expected_outputs screenshot]).empty?
    end
    batch_plan
  end

  def evaluate_action(action:, parsed_logs:, attachment_manifest:, execution_evidence:, used_screenshot_paths:, used_screenshot_hashes:)
    action_id = action['id'].to_s.strip
    relaunch_required = action_requires_relaunch?(action)
    required_types = Array(action['required_evidence_types']).map(&:to_s).map(&:strip).reject(&:empty?)

    checks = []
    gaps = []
    observed_ui_tests = []
    skipped_ui_tests = []
    supporting_unit_tests = []
    observed_inputs = []
    observed_assertions = []
    relaunch_observed = false
    candidate_attachments = []

    passed_ui = parsed_logs[:ui_tests].values.select { |t| t[:status] == 'passed' }
    skipped_ui = parsed_logs[:ui_tests].values.select { |t| t[:status] == 'skipped' }
    passed_unit = parsed_logs[:unit_tests].values.select { |t| t[:status] == 'passed' }

    case action_id
    when 'welcome-import-ufvk-or-zashi'
      welcome_tests = select_tests(passed_ui) { |t| welcome_surface_test?(t) }
      import_click_tests = select_tests(passed_ui) { |t| import_entry_clicked?(t) }
      seed_reject_tests = select_tests(passed_ui) { |t| seed_or_spending_rejection_in_ui?(t) }
      import_complete_tests = select_tests(passed_ui) { |t| import_completed_in_ui?(t) }
      skipped_import = select_tests(skipped_ui) { |t| t[:identifier].match?(/Zashi|Import|Welcome/i) }
      unit_support = select_unit_tests(passed_unit, %w[rejectsBIP39Seed() rejectsSecretExtendedKey() rejectsSecretSharingKey() acceptsUFVKMainnet() importsOrchardNotesFromFixtureDB()])

      record_check(checks, gaps, 'welcome_surface_observed', !welcome_tests.empty?,
                   welcome_tests.map { |t| t[:identifier] },
                   'No passed live UI test observed launching SaneBooks to the Welcome surface')
      record_check(checks, gaps, 'import_entry_clicked', !import_click_tests.empty?,
                   import_click_tests.map { |t| t[:identifier] },
                   'No passed live UI test clicked Import Viewing Key / setup entry')
      record_check(checks, gaps, 'seed_or_spending_key_rejected_in_ui', !seed_reject_tests.empty?,
                   seed_reject_tests.map { |t| t[:identifier] },
                   'No passed live UI test entered a seed/spending key into the Import UI and observed a plain-language rejection error (unit tests alone do not prove UI behavior)')
      skip_note = skipped_import.empty? ? '' : " (skipped UI test: #{skipped_import.map { |t| "#{t[:identifier]}: #{t[:skip_reason]}" }.join('; ')})"
      record_check(checks, gaps, 'import_completed_in_ui', !import_complete_tests.empty?,
                   import_complete_tests.map { |t| t[:identifier] },
                   "No passed live UI test pasted a viewing key or imported a Zashi/Zodl database, continued, and reached Sync or Ledger with a vault banner#{skip_note}")

      observed_ui_tests = (welcome_tests + import_click_tests + seed_reject_tests + import_complete_tests).uniq { |t| t[:identifier] }
      skipped_ui_tests = skipped_import
      supporting_unit_tests = unit_support
      candidate_attachments = attachments_for_tests(attachment_manifest, observed_ui_tests, preferred_patterns: [/import/i, /zashi/i, /welcome/i, /setup-books/i])

    when 'ledger-classify-and-search'
      ledger_open_tests = select_tests(passed_ui) { |t| ledger_opened?(t) }
      search_select_tests = select_tests(passed_ui) { |t| ledger_search_and_select_observed?(t) }
      edit_save_tests = select_tests(passed_ui) { |t| ledger_classify_edit_and_save_observed?(t) }
      relaunch_tests = select_tests(passed_ui) { |t| ledger_relaunch_persistence_observed?(t) }
      unit_support = select_unit_tests(passed_unit, %w[transactionEditorSupportsEveryPersistedClassification() caughtUpRefreshPreservesUserBookkeepingMetadata() fileLedgerPersistsShareHistoryAndActiveVault()])

      relaunch_observed = !relaunch_tests.empty?

      record_check(checks, gaps, 'ledger_opened', !ledger_open_tests.empty?,
                   ledger_open_tests.map { |t| t[:identifier] },
                   'No passed live UI test opened the Ledger for an active vault')
      record_check(checks, gaps, 'search_and_select_note_observed', !search_select_tests.empty?,
                   search_select_tests.map { |t| t[:identifier] },
                   'No passed live UI test typed into ledger search (sanebooks.filter.search), verified row filtering, and selected a note')
      record_check(checks, gaps, 'edit_classification_and_save_observed', !edit_save_tests.empty?,
                   edit_save_tests.map { |t| t[:identifier] },
                   'No passed live UI test edited a note classification/memo/pack inclusion and saved it')
      record_check(checks, gaps, 'relaunch_classification_persistence_observed', relaunch_observed,
                   relaunch_tests.map { |t| t[:identifier] },
                   'No passed live UI test terminated and relaunched SaneBooks to verify saved classification persists across relaunch')

      observed_ui_tests = (ledger_open_tests + search_select_tests + edit_save_tests + relaunch_tests).uniq { |t| t[:identifier] }
      supporting_unit_tests = unit_support
      candidate_attachments = attachments_for_tests(attachment_manifest, observed_ui_tests, preferred_patterns: [/ledger-relaunch/i, /ledger-classify/i, /ledger-minimum/i, /ledger-accessibility-targets/i, /ledger/i])

    when 'proof-pack-share-reader'
      pack_open_tests = select_tests(passed_ui) { |t| proof_pack_opened?(t) }
      disclosure_save_tests = select_tests(passed_ui) { |t| proof_pack_disclosure_password_and_save_observed?(t) }
      reader_roundtrip_tests = select_tests(passed_ui) { |t| proof_pack_reader_roundtrip_observed?(t) }
      unit_support = select_unit_tests(passed_unit, %w[ownerPDFExportWritesValidFileThenRecordsItsFileDigest() swiftWriterMatchesRustGoldenAndOpens() wrongPassphraseHasHonestNonOracleError()])

      record_check(checks, gaps, 'new_proof_pack_opened', !pack_open_tests.empty?,
                   pack_open_tests.map { |t| t[:identifier] },
                   'No passed live UI test opened New Proof Pack')
      record_check(checks, gaps, 'disclosure_password_and_save_observed', !disclosure_save_tests.empty?,
                   disclosure_save_tests.map { |t| t[:identifier] },
                   'No passed live UI test reviewed disclosure, set a password or plaintext warning, and clicked Save File… to write a proof pack')
      record_check(checks, gaps, 'reader_round_trip_observed', !reader_roundtrip_tests.empty?,
                   reader_roundtrip_tests.map { |t| t[:identifier] },
                   'No passed live UI test opened a saved proof pack in Reader, verified password unlock/rejection, and observed classified rows without a viewing key')

      observed_ui_tests = (pack_open_tests + disclosure_save_tests + reader_roundtrip_tests).uniq { |t| t[:identifier] }
      supporting_unit_tests = unit_support
      candidate_attachments = attachments_for_tests(attachment_manifest, observed_ui_tests, preferred_patterns: [/reader-unlocked/i, /share/i, /proof-pack/i, /reader/i])

    when 'discreet-settings-destructive'
      discreet_tests = select_tests(passed_ui) { |t| discreet_toggle_observed?(t) }
      settings_text_tests = select_tests(passed_ui) { |t| settings_text_size_change_observed?(t) }
      relaunch_tests = select_tests(passed_ui) { |t| settings_text_size_relaunch_observed?(t) }
      remove_vault_tests = select_tests(passed_ui) { |t| remove_vault_confirmation_observed?(t) }
      accessibility_only_tests = select_tests(passed_ui) { |t| t[:identifier].include?('AdaptiveEnvironmentMatrix') }
      unit_support = select_unit_tests(passed_unit, %w[settingsPersistAcrossModelRelaunch()])

      relaunch_observed = !relaunch_tests.empty?

      record_check(checks, gaps, 'discreet_toggle_observed', !discreet_tests.empty?,
                   discreet_tests.map { |t| t[:identifier] },
                   'No passed live UI test clicked Discreet mode (sanebooks.privacy.discreet-mode) and confirmed amounts mask in ledger and detail')
      record_check(checks, gaps, 'settings_text_size_changed_observed', !settings_text_tests.empty?,
                   settings_text_tests.map { |t| t[:identifier] },
                   'No passed live UI test opened Settings and changed text size via Settings UI (launch-argument accessibility-text matrix alone does not prove Settings UI mutation)')
      record_check(checks, gaps, 'relaunch_text_size_persistence_observed', relaunch_observed,
                   relaunch_tests.map { |t| t[:identifier] },
                   'No passed live UI test terminated and relaunched SaneBooks to verify text size persists across relaunch (unit test settingsPersistAcrossModelRelaunch alone is not live UI relaunch proof)')
      record_check(checks, gaps, 'remove_vault_confirmation_observed', !remove_vault_tests.empty?,
                   remove_vault_tests.map { |t| t[:identifier] },
                   'No passed live UI test triggered Remove Vault through the confirmation alert and verified local vault state cleared')
      if required_types.include?('fixture')
        record_check(checks, gaps, 'fixture_test_observed', !unit_support.empty?,
                     unit_support.map { |t| t[:identifier] },
                     'Required fixture unit test settingsPersistAcrossModelRelaunch() was not observed passing in unit test logs')
      end

      observed_ui_tests = (discreet_tests + settings_text_tests + relaunch_tests + remove_vault_tests + accessibility_only_tests).uniq { |t| t[:identifier] }
      supporting_unit_tests = unit_support
      candidate_attachments = attachments_for_tests(attachment_manifest, observed_ui_tests, preferred_patterns: [/discreet/i, /settings/i, /remove-vault/i, /ledger-accessibility-text/i])

    when 'dock-menu-keyboard'
      keyboard_tests = select_tests(passed_ui) { |t| keyboard_shortcuts_observed?(t) }
      dock_tests = select_tests(passed_ui) { |t| dock_and_app_menu_observed?(t) }
      external_dock_events = external_observed_dock_events(execution_evidence, action_id)

      record_check(checks, gaps, 'dock_and_app_menu_observed', !dock_tests.empty? || !external_dock_events.empty?,
                   dock_tests.map { |t| t[:identifier] } + (external_dock_events.empty? ? [] : ['execution_evidence:dock_menu']),
                   'No passed live UI test or observed native capture exercised Dock menu / App menu actions (Settings, Import, Open Proof Pack, New Proof Pack) and verified no duplicate windows')
      record_check(checks, gaps, 'keyboard_shortcuts_observed', !keyboard_tests.empty?,
                   keyboard_tests.map { |t| t[:identifier] },
                   'No passed live UI test exercised Cmd-N, Cmd-I, and Cmd-O keyboard shortcuts and verified their destination routes')

      observed_ui_tests = (keyboard_tests + dock_tests).uniq { |t| t[:identifier] }
      candidate_attachments = attachments_for_tests(attachment_manifest, observed_ui_tests, preferred_patterns: [/dock/i, /keyboard-reader/i, /keyboard/i])

    else
      gaps << "No observation verification rules defined for manifest action #{action_id.inspect}; refusing unverified pass"
    end

    if relaunch_required && !relaunch_observed && gaps.none? { |g| g.downcase.include?('relaunch') }
      gaps << "#{action_id} requires relaunch persistence verification, but no terminate-and-relaunch UI sequence was observed"
    end

    selected_screenshot, screenshot_gaps = select_verified_screenshot(
      action_id: action_id,
      candidates: candidate_attachments,
      passed_ui_tests: parsed_logs[:ui_tests],
      used_screenshot_paths: used_screenshot_paths,
      used_screenshot_hashes: used_screenshot_hashes
    )
    record_check(checks, gaps, 'screenshot_verified', !selected_screenshot.nil? && screenshot_gaps.empty?,
                 selected_screenshot ? [selected_screenshot[:relative_path]] : [],
                 screenshot_gaps.empty? ? "No valid on-disk screenshot attachment found for #{action_id}" : screenshot_gaps.join('; '))

    observed_ui_tests.each do |test_record|
      test_record[:events].each do |ev|
        if %w[click type gesture launch terminate].include?(ev[:kind])
          observed_inputs << "#{test_record[:identifier]} @ #{ev[:t]}s: #{ev[:detail]}"
        elsif ev[:kind] == 'check'
          observed_assertions << "#{test_record[:identifier]} @ #{ev[:t]}s: #{ev[:detail]}"
        end
      end
    end

    if action_id == 'dock-menu-keyboard' && external_dock_events
      external_dock_events.each do |ev|
        observed_inputs << "execution_evidence: #{ev['action']} #{ev['target']}".strip
        observed_assertions << "execution_evidence observed_after: #{ev['observed_after']}"
      end
    end

    {
      id: action_id,
      title: action['title'].to_s,
      required_proof_level: action['required_proof_level'].to_s,
      required_evidence_types: required_types,
      relaunch_required: relaunch_required,
      relaunch_observed: relaunch_observed,
      complete: gaps.empty?,
      status: gaps.empty? ? 'passed' : 'incomplete',
      checks: checks,
      gaps: gaps,
      observed_ui_tests: observed_ui_tests.map { |t| summarize_ui_test(t) },
      skipped_ui_tests: skipped_ui_tests.map { |t| { identifier: t[:identifier], skip_reason: t[:skip_reason] } },
      supporting_unit_tests: supporting_unit_tests.map { |t| { identifier: t[:identifier], suite: t[:suite], duration_seconds: t[:duration_seconds], log_path: t[:log_path] } },
      selected_screenshot: selected_screenshot,
      candidate_attachments: candidate_attachments.map { |a| summarize_attachment(a) },
      observed_inputs: observed_inputs.uniq,
      observed_assertions: observed_assertions.uniq,
      declared_steps: Array(action['steps']).map(&:to_s),
      functional_state_description: [action.dig('functional_state', 'description'), Array(action.dig('functional_state', 'setup_steps')).join(' ')].compact.reject(&:empty?).join(' ')
    }
  end

  def action_requires_relaunch?(action)
    failure_classes = Array(action['historical_failure_classes']).map(&:to_s)
    return true if failure_classes.include?('persistence_or_relaunch_reset')

    text = (Array(action['assertions']) + Array(action['expected_outputs']) + Array(action['steps'])).join(' ')
    text.match?(/\brelaunch\b/i)
  end

  def record_check(checks, gaps, name, passed, evidence_refs, gap_message)
    checks << {
      name: name,
      passed: passed,
      evidence: evidence_refs
    }
    gaps << "#{name}: #{gap_message}" unless passed
  end

  def select_tests(tests)
    tests.select { |t| yield(t) }
  end

  def select_unit_tests(unit_tests, names)
    unit_tests.select { |t| names.include?(t[:identifier]) }
  end

  # --- Live XCTest Trace Matchers ---
  # Each matcher inspects actual observed XCTest trace events (Launch, Click,
  # Type, Terminate, Checking existence, etc.) inside passed UI test cases.

  def text_entry_event?(ev)
    return false unless ev[:kind] == 'type'

    # Exclude navigation shortcuts like Cmd-N/I/O/W/,; accept text typing or Cmd-V paste.
    return true if ev[:key].nil?

    ev[:key].downcase == 'v' && ev[:modifiers].to_s.include?('⌘')
  end

  def first_text_entry_index(events, start_at: 0)
    Array(events).each_with_index do |ev, idx|
      next if idx < start_at
      return idx if text_entry_event?(ev)
    end
    nil
  end

  def welcome_surface_test?(test)
    events = test[:events]
    return false if any_event?(events, /Remove Vault|Delete Vault|sanebooks\.settings\.remove-vault/i, kinds: %w[click])

    has_launch?(events) &&
      any_event?(events, /ZecBooks|sanebooks\.onboarding|Private books for shielded Zcash|Open Proof Pack Reader|Set Up Your Books/) &&
      any_event?(events, /Import Viewing Key|sanebooks\.onboarding\.start-owner/)
  end

  def import_entry_clicked?(test)
    events = test[:events]
    click_idx = first_event_index(events, kind: 'click', pattern: /Import Viewing Key|sanebooks\.onboarding\.start-owner/)
    return false unless click_idx

    any_event?(events[(click_idx + 1)..], /Import from Zashi \/ Zodl|Set Up Your Books|Or enter a viewing key/)
  end

  def seed_or_spending_rejection_in_ui?(test)
    events = test[:events]
    return false unless any_event?(events, /Import Viewing Key|Import from Zashi \/ Zodl|Set Up Your Books|viewing key|sanebooks\.import/i)

    input_idx = first_text_entry_index(events)
    return false unless input_idx

    after = events[(input_idx + 1)..]
    any_event?(after, /seed phrase|spending key|recovery words|cannot spend|invalid viewing key|rejected/i, kinds: %w[check])
  end

  def import_completed_in_ui?(test)
    events = test[:events]
    if test[:identifier].include?('PrivateZashiImport') && has_launch?(events)
      return any_event?(events, /ZecBooks|Transaction|New Proof Pack|Share Proof Pack/)
    end

    input_idx = first_text_entry_index(events) ||
                first_event_index(events, kind: 'click', pattern: /Import from Zashi \/ Zodl|Choose.*Database|sanebooks\.import/i)
    return false unless input_idx

    after_input = events[(input_idx + 1)..]
    continue_idx = first_event_index(after_input, kind: 'click', pattern: /Continue|Import|Connect|Confirm/i)
    return false unless continue_idx

    after_continue = after_input[(continue_idx + 1)..]
    any_event?(after_continue, /sanebooks\.vault\.name|sanebooks\.nav\.vault|Sync|Vault|Ledger/i, kinds: %w[check])
  end

  def ledger_opened?(test)
    events = test[:events]
    has_launch?(events) &&
      any_event?(events, /sanebooks\.nav\.vault|sanebooks\.filter\.search|sanebooks\.ledger\.note-row/)
  end

  def ledger_search_and_select_observed?(test)
    events = test[:events]
    search_focus_idx = first_event_index(events, kind: 'click', pattern: /sanebooks\.filter\.search|Search/i)
    return false unless search_focus_idx

    type_idx = first_text_entry_index(events, start_at: search_focus_idx + 1)
    return false unless type_idx

    after_type = events[(type_idx + 1)..]
    select_idx = first_event_index(after_type, kind: 'click', pattern: /sanebooks\.ledger\.note-row|note-row|Transaction/i)
    !select_idx.nil?
  end

  def ledger_classify_edit_and_save_observed?(test)
    events = test[:events]
    edit_idx = first_event_index(events, kinds: %w[click type], pattern: /classification|category|memo|pack|income|expense|sanebooks\.detail|sanebooks\.note/i)
    return false unless edit_idx

    after_edit = events[(edit_idx + 1)..]
    save_idx = first_event_index(after_edit, kind: 'click', pattern: /\bSave\b|sanebooks\.detail\.save/i)
    !save_idx.nil?
  end

  def ledger_relaunch_persistence_observed?(test)
    return false unless ledger_classify_edit_and_save_observed?(test)

    events = test[:events]
    save_idx = first_event_index(events, kind: 'click', pattern: /\bSave\b|sanebooks\.detail\.save/i)
    return false unless save_idx

    transition = test[:relaunch_transitions].find { |tr| tr[:terminate_index] > save_idx }
    return false unless transition

    post_relaunch = events[(transition[:relaunch_index] + 1)..]
    any_event?(post_relaunch, /sanebooks\.ledger\.note-row|classification|memo|income|expense|sanebooks\.detail|sanebooks\.nav\.vault/i, kinds: %w[check click])
  end

  def proof_pack_opened?(test)
    events = test[:events]
    has_launch?(events) &&
      any_event?(events, /"New Proof Pack" StaticText|sanebooks\.pack\.date\.from|Share Proof Pack/)
  end

  def proof_pack_disclosure_password_and_save_observed?(test)
    events = test[:events]
    disclosure_seen = any_event?(events, /Disclosure audit|leaves the vault|Disclosure/i, kinds: %w[check])
    return false unless disclosure_seen

    secret_or_warning_idx =
      first_text_entry_index(events) ||
      first_event_index(events, kind: 'click', pattern: /Encrypted pack|plaintext|without encryption|I understand/i)
    return false unless secret_or_warning_idx

    save_idx = first_event_index(events, kind: 'click', pattern: /Save File|Save Proof Pack|\bSave\b|sanebooks\.share\.save/i, start_at: secret_or_warning_idx)
    !save_idx.nil?
  end

  def proof_pack_reader_roundtrip_observed?(test)
    events = test[:events]
    reader_idx = first_event_index(events, kinds: %w[click type check], pattern: /Open Proof Pack Reader|Choose File|sanebooks\.reader/i)
    return false unless reader_idx

    after_reader = events[(reader_idx + 1)..]
    password_entry_idx = first_text_entry_index(after_reader)
    return false unless password_entry_idx

    unlock_idx = first_event_index(after_reader, kind: 'click', pattern: /\bUnlock\b|sanebooks\.reader\.unlock/i, start_at: password_entry_idx)
    return false unless unlock_idx

    after_unlock = after_reader[(unlock_idx + 1)..]
    retry_idx = first_text_entry_index(after_unlock)
    return false unless retry_idx

    second = first_event_index(after_unlock, kind: 'click', pattern: /\bUnlock\b|sanebooks\.reader\.unlock/i, start_at: retry_idx)
    return false unless second

    results = after_unlock[(second + 1)..]
    any_event?(results, /Category rollup|sanebooks\.reader\.row/i, kinds: %w[check]) &&
      any_event?(results, /SaneBooks-reader-unlocked/i, kinds: %w[attachment])
  end

  def discreet_toggle_observed?(test)
    events = test[:events]
    toggle_idx = first_event_index(events, kind: 'click', pattern: /sanebooks\.privacy\.discreet-mode|Discreet/i)
    return false unless toggle_idx

    after_toggle = events[(toggle_idx + 1)..]
    any_event?(after_toggle, /•••|\*\*\*|masked|hidden|discreet|sanebooks\.amount\.masked|sanebooks\.privacy\.discreet-mode/i, kinds: %w[check])
  end

  def settings_text_size_change_observed?(test)
    events = test[:events]
    settings_idx = first_event_index(events, kinds: %w[click type], pattern: /sanebooks\.nav\.settings|Settings|Type ',' key with modifiers '⌘'/i)
    return false unless settings_idx

    after_settings = events[(settings_idx + 1)..]
    size_idx = first_event_index(after_settings, kind: 'click', pattern: /Extra Large|Text Size|sanebooks\.settings\.text-size|Accessibility/i)
    !size_idx.nil?
  end

  def settings_text_size_relaunch_observed?(test)
    return false unless settings_text_size_change_observed?(test)

    events = test[:events]
    size_idx = first_event_index(events, kind: 'click', pattern: /Extra Large|Text Size|sanebooks\.settings\.text-size|Accessibility/i)
    return false unless size_idx

    transition = test[:relaunch_transitions].find { |tr| tr[:terminate_index] > size_idx }
    return false unless transition

    post_relaunch = events[(transition[:relaunch_index] + 1)..]
    any_event?(post_relaunch, /Extra Large|sanebooks\.settings\.text-size|sanebooks\.ledger\.large-text-scroll|sanebooks\.vault\.name/i, kinds: %w[check click])
  end

  def remove_vault_confirmation_observed?(test)
    events = test[:events]
    remove_idx = first_event_index(events, kind: 'click', pattern: /Remove Vault|Delete Vault|sanebooks\.settings\.remove-vault/i)
    return false unless remove_idx

    after_remove = events[(remove_idx + 1)..]
    confirm_idx = first_event_index(after_remove, kind: 'click', pattern: /Confirm|Remove|Delete|sanebooks\.alert\.confirm/i)
    return false unless confirm_idx

    after_confirm = after_remove[(confirm_idx + 1)..]
    any_event?(after_confirm, /Import Viewing Key|Set Up Your Books|Welcome|sanebooks\.welcome|cleared/i, kinds: %w[check])
  end

  def keyboard_shortcuts_observed?(test)
    events = test[:events]
    cmd_n = events.any? { |ev| ev[:kind] == 'type' && ev[:key] == 'n' && ev[:modifiers].to_s.include?('⌘') }
    cmd_i = events.any? { |ev| ev[:kind] == 'type' && ev[:key] == 'i' && ev[:modifiers].to_s.include?('⌘') }
    cmd_o = events.any? { |ev| ev[:kind] == 'type' && ev[:key] == 'o' && ev[:modifiers].to_s.include?('⌘') }
    return false unless cmd_n && cmd_i && cmd_o

    any_event?(events, /New Proof Pack/, kinds: %w[check]) &&
      any_event?(events, /Import from Zashi \/ Zodl/, kinds: %w[check]) &&
      any_event?(events, /Choose File/, kinds: %w[check])
  end

  def dock_and_app_menu_observed?(test)
    events = test[:events]
    selections = []
    pending = false
    target = nil
    coordinate = false
    events.each do |event|
      detail = event[:detail]
      if event[:kind] == 'click'
        coordinate = false
        if detail.match?(/Right[- ]click .*ZecBooks.*Dock\s*Item/i)
          pending = true
          target = nil
          next
        end
        if pending && detail.match?(/Menu\s*Item/i)
          if detail.start_with?('Click "action:" MenuItem[')
            coordinate = !target.nil?
          else
            selections << detail
          end
        end
        pending = false
      elsif pending && (match = detail.match(/Checking existence of .?"([^"]+)" MenuItem/))
        target = match[1]
      elsif coordinate && detail.start_with?('Find: Elements matching predicate')
        # AX names the clicked item "action:". Require the exact same title
        # during the pre-click check and the coordinate's own resolution.
        selections << target if detail.include?(%("#{target}" IN identifiers))
        coordinate = false
      elsif detail.include?('Get number of matches')
        pending = coordinate = false
      end
    end
    routes = [/Settings/i, /Import Viewing Key/i, /Open Proof Pack/i, /New Proof Pack/i]
    routes.all? { |route| selections.any? { |detail| detail.match?(route) } } &&
      events.count { |ev| ev[:detail].match?(/Get number of matches.*Window/i) } >= 4
  end

  def external_observed_dock_events(execution_evidence, action_id)
    return [] unless execution_evidence.is_a?(Hash)

    events = Array(execution_evidence['events'])
    if execution_evidence['action_results'].is_a?(Hash)
      action_events = Array(execution_evidence.dig('action_results', action_id, 'events'))
      events += action_events
    end
    observed = events.select do |ev|
      ev.is_a?(Hash) &&
        ev['action'].to_s != '' &&
        !ev['observed_after'].nil? &&
        ev['result'].to_s != 'failed' &&
        JSON.generate(ev).match?(/dock|app_menu/i)
    end
    combined = JSON.generate(observed)
    routes_hit = %w[Settings Import Open\ Proof\ Pack New\ Proof\ Pack].count { |r| combined.match?(/#{Regexp.escape(r)}/i) }
    window_checked = combined.match?(/window_count|duplicate_windows|windows/i)
    (routes_hit == 4 && window_checked && combined.match?(/DockItem|Dock Menu|dock_menu/i)) ? observed : []
  end

  def has_launch?(events)
    events.any? { |ev| ev[:kind] == 'launch' }
  end

  def any_event?(events, pattern, kinds: nil)
    Array(events).any? do |ev|
      next false if kinds && !kinds.include?(ev[:kind])

      ev[:detail].match?(pattern)
    end
  end

  def first_event_index(events, pattern:, kind: nil, kinds: nil, start_at: 0)
    allowed_kinds = kinds || (kind ? [kind] : nil)
    Array(events).each_with_index do |ev, idx|
      next if idx < start_at
      next if allowed_kinds && !allowed_kinds.include?(ev[:kind])
      return idx if ev[:detail].match?(pattern)
    end
    nil
  end

  def attachments_for_tests(attachment_manifest, tests, preferred_patterns: [])
    return [] unless attachment_manifest[:ok]

    by_test = attachment_manifest[:attachments_by_test]
    candidates = tests.flat_map { |t| Array(by_test[t[:identifier]]) }
    candidates.sort_by do |att|
      rank = preferred_patterns.index { |pat| att[:logical_name].match?(pat) || att[:suggested_name].match?(pat) }
      [att[:valid] ? 0 : 1, rank || preferred_patterns.length, att[:suggested_name]]
    end
  end

  def select_verified_screenshot(action_id:, candidates:, passed_ui_tests:, used_screenshot_paths:, used_screenshot_hashes:)
    if candidates.empty?
      return [nil, ["No xcresult screenshot attachments mapped to passed UI tests for #{action_id}"]]
    end

    issues = []
    candidates.each do |att|
      test_rec = passed_ui_tests[att[:test_identifier]]
      unless test_rec && test_rec[:status] == 'passed'
        issues << "#{att[:suggested_name]}: test #{att[:test_identifier]} did not pass"
        next
      end
      if !test_rec[:attachments_logged].empty? && !att[:logical_name].empty? &&
         !test_rec[:attachments_logged].include?(att[:logical_name])
        issues << "#{att[:suggested_name]}: attachment #{att[:logical_name].inspect} was not logged by #{att[:test_identifier]}"
        next
      end
      unless att[:valid]
        issues << "#{att[:suggested_name]}: #{att[:issues].join(', ')}"
        next
      end
      if used_screenshot_paths.key?(att[:absolute_path])
        issues << "#{att[:suggested_name]}: screenshot path already used by #{used_screenshot_paths[att[:absolute_path]]}"
        next
      end
      if att[:sha256] && used_screenshot_hashes.key?(att[:sha256])
        issues << "#{att[:suggested_name]}: identical screenshot bytes already used by #{used_screenshot_hashes[att[:sha256]]}"
        next
      end

      used_screenshot_paths[att[:absolute_path]] = action_id
      used_screenshot_hashes[att[:sha256]] = action_id if att[:sha256]
      return [att, []]
    end

    [nil, issues.uniq]
  end

  def summarize_ui_test(test)
    {
      identifier: test[:identifier],
      status: test[:status],
      duration_seconds: test[:duration_seconds],
      log_path: test[:log_path],
      launch_count: test[:launch_count],
      real_terminate_count: test[:real_terminate_count],
      relaunch_observed: test[:relaunch_observed],
      interactive_event_count: test[:interactive_event_count],
      attachments_logged: test[:attachments_logged]
    }
  end

  def summarize_attachment(att)
    {
      test_identifier: att[:test_identifier],
      logical_name: att[:logical_name],
      exported_file_name: att[:exported_file_name],
      relative_path: att[:relative_path],
      exists: att[:exists],
      dimensions: att[:dimensions],
      sha256: att[:sha256],
      valid: att[:valid],
      issues: att[:issues]
    }
  end

  # --- Receipt Persistence (ONLY called when report[:complete] == true on Mini) ---

  def persist_verified_receipt!(report)
    FileUtils.mkdir_p(@artifact_dir)
    FileUtils.mkdir_p(File.dirname(@receipt_path))
    FileUtils.mkdir_p(File.dirname(@mirror_receipt_path))

    contract_meta = fetch_contract_metadata
    action_results = {}
    screenshots = []

    log_excerpt_path = write_observed_log_excerpt(report)

    report[:action_ids].each do |action_id|
      action_rep = report[:actions].fetch(action_id)
      shot = action_rep.fetch(:selected_screenshot)
      raise SweepIncompleteError, "#{action_id}: missing observed inputs or assertions" if action_rep[:observed_inputs].empty? || action_rep[:observed_assertions].empty?

      durable_shot_rel = copy_durable_screenshot(action_id, shot)
      screenshots << durable_shot_rel

      runtime_artifact_rel = write_observed_runtime_artifact(action_id, action_rep, report, durable_shot_rel)

      evidence_items = []
      workflow_artifacts = [runtime_artifact_rel, durable_shot_rel]

      evidence_items << evidence('screenshot', "Observed xcresult screenshot #{shot[:logical_name]} from #{shot[:test_identifier]}", path: durable_shot_rel)

      action_rep[:required_evidence_types].each do |type|
        case type
        when 'mini_runtime'
          evidence_items << evidence('mini_runtime', "Observed live xcresult UI execution trace for #{action_id}", path: runtime_artifact_rel)
        when 'log'
          evidence_items << evidence('log', "Observed xcodebuild xcresult test log excerpt for #{action_id}", path: log_excerpt_path)
          workflow_artifacts << log_excerpt_path
        when 'fixture'
          fixture_rel = write_observed_fixture_artifact(action_id, action_rep, report)
          evidence_items << evidence('fixture', "Observed unit persistence test log evidence for #{action_id}", path: fixture_rel)
          workflow_artifacts << fixture_rel
        when 'screenshot'
          # Already attached above.
        else
          evidence_items << evidence(type, "Observed #{type} evidence from live xcresult run for #{action_id}", path: runtime_artifact_rel)
        end
      end

      action_results[action_id] = {
        'status' => 'passed',
        'proof_level' => action_rep[:required_proof_level],
        'functional_state' => {
          'status' => 'established',
          'detail' => action_rep[:functional_state_description]
        },
        'inputs' => action_rep[:observed_inputs],
        'output_assertions' => action_rep[:observed_assertions],
        'workflow' => {
          'runner' => relative(__FILE__),
          'outcome' => "#{action_rep[:title]} verified from observed live xcresult logs (#{action_rep[:observed_ui_tests].map { |t| t[:identifier] }.join(', ')})",
          'steps_covered' => (action_rep[:complete] && action_rep[:gaps].empty? ? action_rep[:declared_steps] : []),
          'steps_completed' => action_rep[:observed_inputs],
          'artifacts' => workflow_artifacts.uniq
        },
        'evidence' => evidence_items
      }
    end

    receipt = {
      'app' => APP_NAME,
      'status' => 'passed',
      'host' => 'mini',
      'generated_at' => report[:log_files].map { |log| File.mtime(File.expand_path(log[:path], @project_root)) }.min.utc.iso8601,
      'manifest_sha256' => contract_meta.fetch('manifest_sha256'),
      'source_fingerprint' => contract_meta.fetch('source_fingerprint'),
      'tested_action_ids' => report[:action_ids],
      'action_results' => action_results,
      'screenshots' => screenshots.uniq,
      'evidence' => {
        'proof_type' => PROOF_TYPE,
        'logs_dir' => report[:logs_dir],
        'attachment_manifest' => report[:attachment_manifest_path],
        'xcresult_bundles' => report[:xcresult_bundles],
        'log_excerpt' => log_excerpt_path
      }
    }

    write_atomic(@receipt_path, JSON.pretty_generate(receipt) + "\n")
    write_atomic(@mirror_receipt_path, JSON.pretty_generate(receipt) + "\n")
    receipt
  end

  def copy_durable_screenshot(action_id, shot)
    ext = File.extname(shot[:exported_file_name]).downcase
    safe_base = shot[:logical_name].gsub(/[^A-Za-z0-9._-]+/, '-').gsub(/\A-+|-+\z/, '')
    safe_base = action_id if safe_base.empty?
    dest = File.join(@artifact_dir, "#{action_id}-#{safe_base}#{ext}")
    FileUtils.cp(shot[:absolute_path], dest)
    relative(dest)
  end

  def write_observed_runtime_artifact(action_id, action_rep, report, durable_shot_rel)
    payload = {
      'runner' => relative(__FILE__),
      'proof_type' => PROOF_TYPE,
      'action_id' => action_id,
      'generated_at' => Time.now.utc.iso8601,
      'xcresult_bundles' => report[:xcresult_bundles],
      'logs_dir' => report[:logs_dir],
      'attachment_manifest' => report[:attachment_manifest_path],
      'relaunch_required' => action_rep[:relaunch_required],
      'relaunch_observed' => action_rep[:relaunch_observed],
      'observed_ui_tests' => action_rep[:observed_ui_tests],
      'supporting_unit_tests' => action_rep[:supporting_unit_tests],
      'verified_checks' => action_rep[:checks],
      'events' => action_rep[:observed_inputs].map { |entry| { 'action' => 'observed_xcresult_event', 'observed_after' => entry } },
      'screenshot' => {
        'path' => durable_shot_rel,
        'sha256' => action_rep[:selected_screenshot][:sha256],
        'dimensions' => action_rep[:selected_screenshot][:dimensions],
        'test_identifier' => action_rep[:selected_screenshot][:test_identifier]
      }
    }
    dest = File.join(@artifact_dir, "observed-runtime-#{action_id}.json")
    File.write(dest, JSON.pretty_generate(payload) + "\n")
    relative(dest)
  end

  def write_observed_fixture_artifact(action_id, action_rep, report)
    payload = {
      'runner' => relative(__FILE__),
      'proof_type' => 'observed_xcresult_unit_fixture',
      'action_id' => action_id,
      'generated_at' => Time.now.utc.iso8601,
      'xcresult_bundles' => report[:xcresult_bundles],
      'supporting_unit_tests' => action_rep[:supporting_unit_tests],
      'events' => action_rep[:supporting_unit_tests].map { |u| { 'action' => 'unit_test_passed', 'observed_after' => "#{u[:identifier]} passed in #{u[:duration_seconds]}s" } }
    }
    dest = File.join(@artifact_dir, "observed-fixture-#{action_id}.json")
    File.write(dest, JSON.pretty_generate(payload) + "\n")
    relative(dest)
  end

  def write_observed_log_excerpt(report)
    lines = []
    lines << '# Observed Live xcresult Test Summary'
    lines << "generated_at=#{Time.now.utc.iso8601}"
    lines << "logs_dir=#{report[:logs_dir]}"
    lines << "attachment_manifest=#{report[:attachment_manifest_path]}"
    report[:xcresult_bundles].each { |b| lines << "xcresult=#{b}" }
    report[:action_ids].each do |action_id|
      rep = report[:actions].fetch(action_id)
      lines << "action=#{action_id} status=#{rep[:status]} relaunch_required=#{rep[:relaunch_required]} relaunch_observed=#{rep[:relaunch_observed]}"
      rep[:observed_ui_tests].each do |t|
        lines << "  ui_test=#{t[:identifier]} status=#{t[:status]} duration=#{t[:duration_seconds]}s launches=#{t[:launch_count]} terminates=#{t[:real_terminate_count]}"
      end
      if rep[:selected_screenshot]
        s = rep[:selected_screenshot]
        lines << "  screenshot=#{s[:relative_path]} sha256=#{s[:sha256]} dims=#{s[:dimensions]&.join('x')}"
      end
    end
    dest = File.join(@artifact_dir, 'observed-xcresult-log-summary.txt')
    File.write(dest, lines.join("\n") + "\n")
    relative(dest)
  end

  def fetch_contract_metadata
    return @contract_report_provider.call if @contract_report_provider

    out, status = Open3.capture2e(@sanemaster_path, 'customer_ui_contract', '--json', '--no-exit')
    raise SweepError, "Could not read customer UI contract report: #{out}" unless status.success?

    json_text = out[/\{.*\}/m]
    raise SweepError, "Could not find JSON in customer UI contract output: #{out}" if json_text.nil?

    JSON.parse(json_text)
  end

  def write_failure_diagnostics(report)
    FileUtils.mkdir_p(@output_dir)
    txt_path = File.join(@output_dir, "customer-ui-action-sweep-failed-#{@timestamp}.txt")
    json_path = File.join(@output_dir, "customer-ui-coverage-gaps-#{@timestamp}.json")

    File.write(txt_path, format_diagnostic_text(report) + "\n")
    serializable = report.reject { |k, _| %i[parsed_logs attachment_manifest].include?(k) }
    File.write(json_path, JSON.pretty_generate(serializable) + "\n")
    [relative(txt_path), relative(json_path)]
  end

  def emit_diagnostic_output(report)
    if @json_output
      serializable = report.reject { |k, _| %i[parsed_logs attachment_manifest].include?(k) }
      puts JSON.pretty_generate(serializable)
    else
      puts format_diagnostic_text(report)
    end
  end

  def format_diagnostic_text(report)
    lines = []
    lines << 'SaneBooks Customer UI Action Sweep — Coverage Diagnostics'
    lines << "Status: #{report[:complete] ? 'COMPLETE' : 'INCOMPLETE (receipt blocked — no receipt written)'}"
    lines << "Logs dir: #{report[:logs_dir] || 'missing'}"
    lines << "Attachment manifest: #{report[:attachment_manifest_path] || 'missing'}"
    lines << "xcresult bundles: #{report[:xcresult_bundles].empty? ? 'none' : report[:xcresult_bundles].join(', ')}"
    lines << "Total gaps: #{report[:total_gap_count]}"

    unless report[:global_gaps].empty?
      lines << ''
      lines << 'Global gaps:'
      report[:global_gaps].each { |gap| lines << "  - #{gap}" }
    end

    report[:action_ids].each do |action_id|
      rep = report[:actions].fetch(action_id)
      lines << ''
      lines << "[#{rep[:complete] ? 'PASS' : 'GAP'}] #{action_id} — #{rep[:title]}"
      lines << "  Relaunch required: #{rep[:relaunch_required]} | Relaunch observed: #{rep[:relaunch_observed]}"
      lines << "  Observed UI tests: #{rep[:observed_ui_tests].empty? ? 'none' : rep[:observed_ui_tests].map { |t| "#{t[:identifier]} (#{t[:duration_seconds]}s)" }.join(', ')}"
      unless rep[:skipped_ui_tests].empty?
        lines << "  Skipped UI tests: #{rep[:skipped_ui_tests].map { |t| "#{t[:identifier]} (#{t[:skip_reason]})" }.join(', ')}"
      end
      unless rep[:supporting_unit_tests].empty?
        lines << "  Supporting unit tests (not UI proof): #{rep[:supporting_unit_tests].map { |t| t[:identifier] }.join(', ')}"
      end
      rep[:checks].each do |chk|
        mark = chk[:passed] ? 'OK' : 'MISSING'
        lines << "  [#{mark}] #{chk[:name]}#{chk[:evidence].empty? ? '' : " (#{chk[:evidence].join(', ')})"}"
      end
      unless rep[:gaps].empty?
        lines << '  Missing proof:'
        rep[:gaps].each { |gap| lines << "    - #{gap}" }
      end
    end

    lines.join("\n")
  end

  def build_incomplete_summary(report, failure_txt: nil, gap_json: nil)
    parts = ["Customer UI action sweep failed: #{report[:total_gap_count]} coverage gap(s) across #{report[:incomplete_action_ids].length} action(s) (#{report[:incomplete_action_ids].join(', ')}); no receipt written."]
    parts << "Failure report: #{failure_txt}" if failure_txt
    parts << "Gap JSON: #{gap_json}" if gap_json
    parts.join(' ')
  end

  def evidence(type, detail, path: nil)
    item = { 'type' => type, 'detail' => detail.to_s }
    item['path'] = path if path
    item
  end

  def write_atomic(path, content)
    tmp = "#{path}.tmp.#{$$}"
    File.write(tmp, content)
    File.rename(tmp, path)
  ensure
    FileUtils.rm_f(tmp) if defined?(tmp) && tmp && File.exist?(tmp)
  end

  def relative(path)
    TestLogParser.relative_path(path, @project_root)
  end

  def self.parse_cli_options(argv)
    options = {
      logs_dir: nil,
      execution_evidence_path: nil,
      diagnose_only: false,
      json_output: false
    }
    parser = OptionParser.new do |opts|
      opts.banner = 'Usage: ruby scripts/customer_ui_action_sweep.rb [options]'
      opts.on('--logs-dir DIR', 'Directory containing live *-test.log and attachments/manifest.json') { |v| options[:logs_dir] = v }
      opts.on('--execution-evidence PATH', 'Optional observed native execution evidence JSON') { |v| options[:execution_evidence_path] = v }
      opts.on('--diagnose', '--audit-only', 'Inspect live logs and report coverage gaps without writing receipts') { options[:diagnose_only] = true }
      opts.on('--json', 'Emit JSON report output') { options[:json_output] = true }
    end
    parser.parse!(argv.dup)
    options
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    opts = SaneBooksCustomerUIActionSweep.parse_cli_options(ARGV)
    SaneBooksCustomerUIActionSweep.new(**opts).run
  rescue SaneBooksCustomerUIActionSweep::SweepError, OptionParser::ParseError => e
    warn e.message
    exit 1
  end
end
