require_relative 'test_helper'
require 'optparse'

puts "Running CLI unit tests..."

# Test Case 1: CLI::Kernel option definitions and validation
opts = {}
parser = OptionParser.new
KernelWork::CLI::Kernel.set_opts(:backport_todo, parser, opts)
parser.parse(["--upstream-ref", "v6.4", "--base-ref", "v6.3", "--fixes"])

raise "opts[:upstream_ref] not parsed" unless opts[:upstream_ref] == "v6.4"
raise "opts[:base_ref] not parsed" unless opts[:base_ref] == "v6.3"
raise "opts[:filter][:fixes] not parsed" unless opts.dig(:filter, :fixes) == true

KernelWork::CLI::Kernel.check_opts(opts)
puts "Test Case 1 (CLI::Kernel.set_opts and check_opts) Passed"

# Test Case 2: CLI::Kernel execution with test repos
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  ks = env[:kernel_source]
  toolbox = env[:toolbox]
  cli = KernelWork::CLI::Kernel.new
  cli.toolbox = toolbox

  raise "cli.toolbox not set" unless cli.toolbox == toolbox
  raise "cli.linux not set" unless cli.linux == linux
  raise "cli.kernel_source not set" unless cli.kernel_source == ks
  raise "cli.workflow not set" unless cli.workflow.is_a?(KernelWork::Workflow)

  # Test Toolbox branch verification methods
  raise "verify_linux_branch! mismatch" unless toolbox.verify_linux_branch! == "master"
  raise "verify_kernel_source_branch! mismatch" unless toolbox.verify_kernel_source_branch! == "master"
  branches = toolbox.verify_branches!
  raise "verify_branches! mismatch" unless branches == ["master", "master"]

  # Run backport_todo when there are no commits left
  cli.backport_todo(upstream_ref: "HEAD", base_ref: "HEAD", filter: KernelWork::CommitFilter.new)

  puts "Test Case 2 (CLI::Kernel initialization and backport_todo) Passed"
end

# Test Case 3: CLI::Config Actions
TestHelper.with_test_repos do |_env|
  action = KernelWork::CLI::Config::ConfigAction.new
  action.diff({})

  branch_action = KernelWork::CLI::Config::BranchCLI::BranchAction.new
  branch_action.list({ raw: true })

  filter_action = KernelWork::CLI::Config::FilterCLI::FilterAction.new
  filter_action.list({ raw: true })

  target_action = KernelWork::CLI::Config::TargetCLI::TargetAction.new
  # Test target add
  target_action.add({ target: "testvm", host: "root@192.168.1.100", branch: "SLE15-SP6", port: 2222, default: true })
  raise "Expected testvm in targets" unless KernelWork.config.settings.dig(:test, :targets, :testvm)
  raise "Expected testvm to be default" unless KernelWork.config.settings.dig(:test, :default_target) == "testvm"

  # Test target update
  target_action.add({ target: "testvm", branch: "SLE15-SP7" })
  raise "Expected updated branch SLE15-SP7" unless KernelWork.config.settings.dig(:test, :targets, :testvm, :branch) == "SLE15-SP7"

  # Test target show
  target_action.show({ target: "testvm" })

  # Test target list
  target_action.list({ raw: true })
  target_action.list({ raw: false })

  # Test target default
  target_action.default({})
  target_action.default({ clear: true })
  raise "Expected default target cleared" unless KernelWork.config.settings.dig(:test, :default_target).nil?
  target_action.default({ target: "testvm" })
  raise "Expected testvm set as default" unless KernelWork.config.settings.dig(:test, :default_target) == "testvm"

  # Test target delete
  target_action.delete({ target: "testvm" })
  raise "Expected testvm deleted" if KernelWork.config.settings.dig(:test, :targets, :testvm)
  raise "Expected default cleared upon delete" unless KernelWork.config.settings.dig(:test, :default_target).nil?

  # Test show/delete error on nonexistent target
  begin
    target_action.show({ target: "nonexistent" })
    raise "Expected TestTargetNotFoundError"
  rescue KernelWork::TestTargetNotFoundError
    # Expected
  end

  puts "Test Case 3 (CLI::Config actions) Passed"
end

# Test Case 4: LinuxBuildOpts & CLI::BuildOpts unit tests
expected_arch = KernelWork.config.linux.build_opts.arch
expected_build = KernelWork.config.linux.build_opts.build
expected_subset = KernelWork.config.linux.build_opts.build_subset || []

l_default = KernelWork::LinuxBuildOpts.new
raise "LinuxBuildOpts default arch should match config" unless l_default.arch == expected_arch
raise "LinuxBuildOpts default build should match config" unless l_default.build == expected_build
raise "LinuxBuildOpts default build_subset should match config" unless l_default.build_subset == expected_subset
raise "LinuxBuildOpts to_h failed" unless l_default.to_h[:arch] == expected_arch

b_default = KernelWork::CLI::BuildOpts.new
raise "CLI::BuildOpts should inherit from LinuxBuildOpts" unless b_default.is_a?(KernelWork::LinuxBuildOpts)
raise "Default arch should match config" unless b_default.arch == expected_arch
raise "Default build should match config" unless b_default.build == expected_build
raise "Default build_subset should match config" unless b_default.build_subset == expected_subset

b_custom = KernelWork::CLI::BuildOpts.new(
  arch: :aarch64,
  j: 8,
  cc: "clang",
  hostcc: "clang",
  verbose: true,
  old_kernel: true,
  full: true,
  build: true,
  build_subset: ["drivers/infiniband"]
)
raise "arch mismatch" unless b_custom.arch == :aarch64
raise "j mismatch" unless b_custom.j == 8
raise "cc mismatch" unless b_custom.cc == "clang"
raise "verbose mismatch" unless b_custom.verbose == true
raise "old_kernel mismatch" unless b_custom.old_kernel == true
raise "full mismatch" unless b_custom.full == true
raise "build mismatch" unless b_custom.build == true
raise "subset mismatch" unless b_custom.build_subset == ["drivers/infiniband"]

# Test from_opts conversion from hash
opts_hash = {
  arch: "s390x",
  j: 16,
  cc: "gcc-10",
  hostcc: "gcc-10",
  build_verbose: true,
  old_kernel: false,
  oldconfig_full: true,
  build: true,
  build_subset: ["kernel/"]
}
b_from_hash = KernelWork::CLI::BuildOpts.from_opts(opts_hash)
raise "from_opts should return a LinuxBuildOpts" unless b_from_hash.is_a?(KernelWork::LinuxBuildOpts)
raise "from_opts arch mismatch" unless b_from_hash.arch == :s390x
raise "from_opts j mismatch" unless b_from_hash.j == 16
raise "from_opts cc mismatch" unless b_from_hash.cc == "gcc-10"
raise "from_opts verbose mismatch" unless b_from_hash.verbose == true
raise "from_opts full mismatch" unless b_from_hash.full == true
raise "from_opts build mismatch" unless b_from_hash.build == true
raise "from_opts subset mismatch" unless b_from_hash.build_subset == ["kernel/"]

# Test OptionParser integration
parser = OptionParser.new
parsed_opts = {}
KernelWork::CLI::BuildOpts.add_options(parser, parsed_opts, with_build: true, with_verbose: true, with_old_kernel: true, with_full: true, with_subset: true)
parser.parse(["-B", "-a", "x86_64", "-j", "4", "-v", "-o", "-F", "-p", "drivers/net"])

raise "parsed build flag failed" unless parsed_opts[:build] == true
raise "parsed arch failed" unless parsed_opts[:arch] == :x86_64
raise "parsed j failed" unless parsed_opts[:j] == 4
raise "parsed verbose failed" unless parsed_opts[:build_verbose] == true
raise "parsed old_kernel failed" unless parsed_opts[:old_kernel] == true
raise "parsed full failed" unless parsed_opts[:oldconfig_full] == true
raise "parsed path failed" unless parsed_opts[:build_subset] == ["drivers/net"]
raise "parsed build_opts obj failed" unless parsed_opts[:build_opts].is_a?(KernelWork::CLI::BuildOpts)
raise "parsed build_opts.build failed" unless parsed_opts[:build_opts].build == true

# Test --no-build flag
parser_nobuild = OptionParser.new
parsed_nobuild_opts = {}
KernelWork::CLI::BuildOpts.add_options(parser_nobuild, parsed_nobuild_opts, with_build: true)
parser_nobuild.parse(["--no-build"])
raise "parsed --no-build failed" unless parsed_nobuild_opts[:build] == false
raise "parsed --no-build build_opts.build failed" unless parsed_nobuild_opts[:build_opts].build == false

puts "Test Case 4 (LinuxBuildOpts and CLI::BuildOpts unit tests and option parsing) Passed"

# Test Case 4B: Global Config Integration for BuildOpts & LinuxBuildOpts
original_build_opts = KernelWork.config.settings[:linux][:build_opts].dup
begin
  # Configure build: true, arch: "arm64", build_subset: "drivers/infiniband"
  KernelWork.config.settings[:linux][:build_opts] = {
    arch: "arm64",
    j: 32,
    cc: nil,
    hostcc: nil,
    verbose: true,
    old_kernel: false,
    full: false,
    build: true,
    build_subset: "drivers/infiniband"
  }

  # LinuxBuildOpts should inherit global config defaults
  l_configured = KernelWork::LinuxBuildOpts.new
  raise "l_configured build should be true" unless l_configured.build == true
  raise "l_configured arch should be coerced to :arm64" unless l_configured.arch == :arm64
  raise "l_configured j should be 32" unless l_configured.j == 32
  raise "l_configured verbose should be true" unless l_configured.verbose == true
  raise "l_configured build_subset should be array" unless l_configured.build_subset == ["drivers/infiniband"]

  # CLI::BuildOpts should inherit global config defaults
  b_configured = KernelWork::CLI::BuildOpts.new
  raise "b_configured build should be true" unless b_configured.build == true
  raise "b_configured arch should be :arm64" unless b_configured.arch == :arm64

  # Test kernel scp action defaults when build: true configured
  scp_parser = OptionParser.new
  scp_opts = { action: :scp }
  KernelWork::CLI::Kernel.set_opts(:scp, scp_parser, scp_opts)
  raise "scp should default build to true from config" unless scp_opts[:build] == true
  raise "scp build_opts should have build: true" unless scp_opts[:build_opts].build == true

  # Override with --no-build on scp
  scp_parser.parse(["--no-build"])
  raise "scp --no-build should override build to false" unless scp_opts[:build] == false
  raise "scp build_opts.build should be false after --no-build" unless scp_opts[:build_opts].build == false

  # Test kernel git_fixes action defaults when build: true configured
  fixes_parser = OptionParser.new
  fixes_opts = { action: :git_fixes }
  KernelWork::CLI::Kernel.set_opts(:git_fixes, fixes_parser, fixes_opts)
  raise "git_fixes should default build to true from config" unless fixes_opts[:build] == true
  raise "git_fixes build_opts should have build: true" unless fixes_opts[:build_opts].build == true

  # Override with --no-build on git_fixes
  fixes_parser.parse(["--no-build"])
  raise "git_fixes --no-build should override build to false" unless fixes_opts[:build] == false

  # Test CVE apply action defaults when build: true configured
  cve_parser = OptionParser.new
  cve_opts = { action: :apply }
  KernelWork::CLI::CVE::CveAction.set_opts(:apply, cve_parser, cve_opts)
  raise "cve apply should default build to true from config" unless cve_opts[:build] == true

  cve_parser.parse(["--no-build"])
  raise "cve apply --no-build should override build to false" unless cve_opts[:build] == false

  # Test explicit false parameter overrides config true
  l_explicit_false = KernelWork::LinuxBuildOpts.new(build: false)
  raise "explicit false should override config true" unless l_explicit_false.build == false
ensure
  KernelWork.config.settings[:linux][:build_opts] = original_build_opts
end

puts "Test Case 4B (Global Config Integration for BuildOpts) Passed"

# Test Case 5: CommitFilter and CLI::CommitFilter unit tests and option parsing
f_default = KernelWork::CommitFilter.new
raise "default paths should be empty" unless f_default.paths == []
raise "default exclude_paths should be empty" unless f_default.exclude_paths == []
raise "default fixes should be false" unless f_default.fixes == false
raise "default grep should be nil" unless f_default.grep.nil?
raise "default author should be nil" unless f_default.author.nil?
raise "default skip_treewide should be false" unless f_default.skip_treewide == false

f_custom = KernelWork::CommitFilter.new(
  paths: ["drivers/net"],
  exclude_paths: ["drivers/net/wireless"],
  fixes: true,
  grep: "mlx5",
  author: "Alice",
  skip_treewide: true
)
raise "custom paths failed" unless f_custom.paths == ["drivers/net"]
raise "custom exclude_paths failed" unless f_custom.exclude_paths == ["drivers/net/wireless"]
raise "custom fixes failed" unless f_custom.fixes == true
raise "custom grep failed" unless f_custom.grep == "mlx5"
raise "custom author failed" unless f_custom.author == "Alice"
raise "custom skip_treewide failed" unless f_custom.skip_treewide == true

# Test to_h and from_h
f_hash = f_custom.to_h
f_from_h = KernelWork::CommitFilter.from_h(f_hash)
raise "from_h paths mismatch" unless f_from_h.paths == ["drivers/net"]
raise "from_h fixes mismatch" unless f_from_h.fixes == true
raise "from_h grep mismatch" unless f_from_h.grep == "mlx5"

# Test overlay
f_overlay = f_custom.overlay(KernelWork::CommitFilter.new(paths: ["drivers/infiniband"], grep: "rdma"))
raise "overlay paths failed" unless f_overlay.paths == ["drivers/net", "drivers/infiniband"]
raise "overlay grep failed" unless f_overlay.grep == "rdma"
raise "overlay fixes preserved failed" unless f_overlay.fixes == true

# Test query generation, pathspecs, and post_filter
raise "pathspecs failed" unless f_custom.pathspecs == ["drivers/net", "':(exclude)drivers/net/wireless'"]
cmd = f_custom.git_command("HEAD", "HEAD~1")
raise "git_command rev-list failed" unless cmd.include?("rev-list --no-merges HEAD ^HEAD~1")
raise "git_command grep failed" unless cmd.include?("--grep='mlx5'")
raise "git_command author failed" unless cmd.include?("--author='Alice'")
raise "git_command fixes failed" unless cmd.include?("--grep='Fixes:'")

post_filtered = f_custom.post_filter(["1111111111111111111111111111111111111111 tree-wide: fix all", "2222222222222222222222222222222222222222 net: fix mlx5"])
raise "post_filter treewide failed" unless post_filtered.length == 1 && post_filtered[0].include?("net: fix mlx5")

# Test compulsory runner in filter_commits
begin
  f_custom.filter_commits("HEAD", "HEAD~1", nil)
  raise "Expected ArgumentError for missing runner"
rescue ArgumentError
  # Expected
end

# Test filter_commits execution with mock runner and block streaming
mock_runner = Object.new
mock_runner.define_singleton_method(:path) { "/mock/linux" }
mock_runner.define_singleton_method(:runGit) { |_cmd| "2222222222222222222222222222222222222222 net: fix mlx5\n" }
mock_runner.define_singleton_method(:log) { |_level, _msg| }

streamed = []
res = f_custom.filter_commits("HEAD", "HEAD~1", mock_runner) do |commit, idx, total|
  streamed << [commit.sha, idx, total]
end
raise "filter_commits return count failed" unless res.length == 1
raise "filter_commits streaming block failed" unless streamed == [["2222222222222222222222222222222222222222", 0, 1]]

# Test CLI::CommitFilter option parser
filter_parser = OptionParser.new
parsed_filter_opts = {}
KernelWork::CLI::CommitFilter.add_options(filter_parser, parsed_filter_opts)
filter_parser.parse(["-p", "drivers/net", "-e", "drivers/net/wireless", "-F", "-g", "fix", "--author", "Bob", "-T"])
f_resolved = KernelWork::CLI::CommitFilter.from_opts(parsed_filter_opts)
raise "f_resolved paths failed" unless f_resolved.paths == ["drivers/net"]
raise "f_resolved exclude_paths failed" unless f_resolved.exclude_paths == ["drivers/net/wireless"]
raise "f_resolved fixes failed" unless f_resolved.fixes == true
raise "f_resolved grep failed" unless f_resolved.grep == "fix"
raise "f_resolved author failed" unless f_resolved.author == "Bob"
raise "f_resolved skip_treewide failed" unless f_resolved.skip_treewide == true

puts "Test Case 5 (CommitFilter and CLI::CommitFilter unit tests and option parsing) Passed"

# Test Case 6: Config linux & kernel_source renaming and deprecated config error
cfg = KernelWork::Config.new
raise "Config linux not accessible" unless cfg.linux.remote == "SUSE"
raise "Config kernel_source not accessible" unless cfg.kernel_source.remote == "origin"
raise "Config settings[:linux] missing" unless cfg.settings[:linux].is_a?(Hash)
raise "Config settings[:kernel_source] missing" unless cfg.settings[:kernel_source].is_a?(Hash)
raise "Config upstream should not be a method" if cfg.respond_to?(:upstream)
raise "Config suse should not be a method" if cfg.respond_to?(:suse)

# Test DeprecatedConfigError on old config names
Dir.mktmpdir do |dir|
  old_upstream_file = File.join(dir, "old_upstream.yml")
  File.write(old_upstream_file, { upstream: { remote: "OLD" } }.to_yaml)
  orig_path = KernelWork::Config.custom_config_path
  begin
    KernelWork::Config.custom_config_path = old_upstream_file
    raised = false
    begin
      KernelWork::Config.new
    rescue KernelWork::DeprecatedConfigError
      raised = true
    end
    raise "DeprecatedConfigError not raised for upstream" unless raised

    old_suse_file = File.join(dir, "old_suse.yml")
    File.write(old_suse_file, { suse: { remote: "OLD" } }.to_yaml)
    KernelWork::Config.custom_config_path = old_suse_file
    raised = false
    begin
      KernelWork::Config.new
    rescue KernelWork::DeprecatedConfigError
      raised = true
    end
    raise "DeprecatedConfigError not raised for suse" unless raised
  ensure
    KernelWork::Config.custom_config_path = orig_path
  end
end

# Test Case 7: CLI::Kernel option ordering and commit resolution (-c, -b, -f)
parser = OptionParser.new
opts = {}
KernelWork::CLI::Kernel.set_opts(:scp, parser, opts)
parser.parse(["-s", "-c", "sha1", "-b", "12345", "-c", "sha2", "-b", "CVE-2026-9999"])

raise "-s should set opts[:series] = true" unless opts[:series] == true
raise "Option ordering not preserved" unless opts[:commits] == [
  { type: :sha, value: "sha1" },
  { type: :bug, value: "12345" },
  { type: :sha, value: "sha2" },
  { type: :bug, value: "CVE-2026-9999" }
]

long_parser = OptionParser.new
long_opts = {}
KernelWork::CLI::Kernel.set_opts(:scp, long_parser, long_opts)
long_parser.parse(["--series", "-c", "sha1"])
raise "--series should set opts[:series] = true" unless long_opts[:series] == true

extract_parser = OptionParser.new
extract_opts = {}
KernelWork::CLI::Kernel.set_opts(:extract_patch, extract_parser, extract_opts)
extract_parser.parse(["-b", "bsc#12345", "-c", "sha3", "-F", "mypatch.patch", "-f", "mycommits.txt"])

raise "Extract patch options not parsed" unless extract_opts[:commits] == [
  { type: :bug, value: "bsc#12345" },
  { type: :sha, value: "sha3" },
  { type: :file, value: "mycommits.txt" }
]
raise "Extract patch filename not parsed" unless extract_opts[:filename] == "mypatch.patch"
raise "Extract patch file not parsed" unless extract_opts[:file] == "mycommits.txt"

# Test resolve_commits in execution environment
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  ks = env[:kernel_source]
  cli = KernelWork::CLI::Kernel.new
  cli.linux = linux
  cli.kernel_source = ks
  linux.instance_variable_set(:@branch, "master")
  ks.branch = "master"

  Dir.mktmpdir do |tracker_dir|
    cves_dir = File.join(tracker_dir, "cves")
    FileUtils.mkdir_p(cves_dir)
    File.write(File.join(cves_dir, "12345.json"), JSON.pretty_generate({
      bug_id: "12345",
      cve: "CVE-2026-1234",
      fix_sha: "1111111111111111111111111111111111111111",
      summary: "Test bug 1",
      distros: [],
      branches: {}
    }))
    File.write(File.join(cves_dir, "99999.json"), JSON.pretty_generate({
      bug_id: "99999",
      cve: "CVE-2026-9999",
      fix_sha: "2222222222222222222222222222222222222222",
      summary: "Test bug 2",
      distros: [],
      branches: {}
    }))
    File.write(File.join(cves_dir, "88888.json"), JSON.pretty_generate({
      bug_id: "88888",
      cve: "CVE-2026-8888",
      fix_sha: nil,
      summary: "Test bug without sha",
      distros: [],
      branches: {}
    }))

    tracker = KernelWork::CveLocalTracker.new({ data_repo: tracker_dir })
    cli.cve_tracker = tracker

    # 1. Test resolving ordered options (-c, -b)
    commits = cli.send(:resolve_commits, {
      commits: [
        { type: :sha, value: "sha1" },
        { type: :bug, value: "12345" },
        { type: :sha, value: "sha2" },
        { type: :bug, value: "CVE-2026-9999" }
      ]
    })

    raise "Wrong number of resolved commits" unless commits.length == 4
    raise "Commit 0 sha mismatch" unless commits[0].sha == "sha1"
    raise "Commit 1 sha mismatch" unless commits[1].sha == "1111111111111111111111111111111111111111"
    raise "Commit 1 extra_desc mismatch" unless commits[1].extra_desc == "CVE-2026-1234 bsc#12345"
    raise "Commit 2 sha mismatch" unless commits[2].sha == "sha2"
    raise "Commit 3 sha mismatch" unless commits[3].sha == "2222222222222222222222222222222222222222"
    raise "Commit 3 extra_desc mismatch" unless commits[3].extra_desc == "CVE-2026-9999 bsc#99999"

    # 2. Test resolving with a file
    file_path = File.join(tracker_dir, "commits.txt")
    File.write(file_path, <<~EOF
      # A comment
      3333333333333333333333333333333333333333 # Subject text
      CVE-2026-1234
      4444444444444444444444444444444444444444
    EOF
    )

    commits_file = cli.send(:resolve_commits, {
      commits: [
        { type: :sha, value: "sha_first" },
        { type: :file, value: file_path },
        { type: :sha, value: "sha_last" }
      ]
    })

    raise "Wrong number of commits from file" unless commits_file.length == 5
    raise "First commit mismatch" unless commits_file[0].sha == "sha_first"
    raise "File commit 1 mismatch" unless commits_file[1].sha == "3333333333333333333333333333333333333333"
    raise "File commit 2 (CVE) mismatch" unless commits_file[2].sha == "1111111111111111111111111111111111111111"
    raise "File commit 3 mismatch" unless commits_file[3].sha == "4444444444444444444444444444444444444444"
    raise "Last commit mismatch" unless commits_file[4].sha == "sha_last"

    # Test CommitResolver.resolve directly with unified string and file inputs
    resolver = KernelWork::CommitResolver.new(linux: linux, tracker: tracker)
    direct_commits = resolver.resolve([
      "sha_first",
      "3333333333333333333333333333333333333333 # Subject text",
      "CVE-2026-1234",
      "bsc#99999"
    ], file: file_path)
    raise "CommitResolver direct count mismatch" unless direct_commits.length == 7
    raise "Direct commit subject mismatch" unless direct_commits[1].subject == "Subject text"
    raise "Direct bsc commit mismatch" unless direct_commits[3].sha == "2222222222222222222222222222222222222222"

    # 3. Test BugNotFoundError
    begin
      cli.send(:resolve_commits, { commits: [{ type: :bug, value: "999999" }] })
      raise "BugNotFoundError not raised"
    rescue KernelWork::BugNotFoundError
      # Expected
    end

    # 4. Test FixShaNotFoundError
    begin
      cli.send(:resolve_commits, { commits: [{ type: :bug, value: "88888" }] })
      raise "FixShaNotFoundError not raised"
    rescue KernelWork::FixShaNotFoundError
      # Expected
    end

    # 5. Test FileNotFoundError
    begin
      cli.send(:resolve_commits, { file: File.join(tracker_dir, "nonexistent.txt") })
      raise "FileNotFoundError not raised"
    rescue KernelWork::FileNotFoundError
      # Expected
    end

    # 6. Test MissingArgumentError
    begin
      cli.scp({ commits: [] })
      raise "MissingArgumentError not raised for scp"
    rescue KernelWork::MissingArgumentError
      # Expected
    end
    begin
      cli.extract_patch({ commits: [] })
      raise "MissingArgumentError not raised for extract_patch"
    rescue KernelWork::MissingArgumentError
      # Expected
    end
  end
end

puts "Test Case 7 (CLI::Kernel option ordering and commit resolution) Passed"

# Test Case 8: CommitResolver and CLI::Kernel series resolution and expansion
TestHelper.with_test_repos do |env|
  linux = env[:linux]
  ks = env[:kernel_source]

  c1 = KernelWork::Commit.new("1111111111111111111111111111111111111111", path: linux.path)
  c2 = KernelWork::Commit.new("2222222222222222222222222222222222222222", path: linux.path)
  c3 = KernelWork::Commit.new("3333333333333333333333333333333333333333", path: linux.path)
  c4_standalone = KernelWork::Commit.new("4444444444444444444444444444444444444444", path: linux.path)

  # Mock series resolver
  mock_series_resolver = Object.new
  mock_series_resolver.define_singleton_method(:resolve) do |commit|
    case commit.sha
    when c1.sha, c2.sha, c3.sha
      [c1, c2, c3]
    else
      []
    end
  end

  resolver = KernelWork::CommitResolver.new(linux: linux, series_resolver: mock_series_resolver)

  # 1. Default (series_resolve: false, series_expand: false) - Lore is not queried, commit kept as-is
  res_default = resolver.resolve(["1111111111111111111111111111111111111111"])
  raise "Default should return 1 commit" unless res_default.length == 1
  raise "Default commit series should be nil" unless res_default[0].series.nil?

  # 2. series_resolve: true, series_expand: false - series attribute populated, list not expanded
  res_resolved_only = resolver.resolve(
    ["1111111111111111111111111111111111111111", "4444444444444444444444444444444444444444"],
    series_resolve: true,
    series_expand: false
  )
  raise "Resolved-only should return 2 commits" unless res_resolved_only.length == 2
  raise "Resolved-only commit 0 series should have 3 items" unless res_resolved_only[0].series == [c1, c2, c3]
  raise "Resolved-only commit 1 series should be empty" unless res_resolved_only[1].series == []

  # 3. series_expand: true - expands series and deduplicates
  res_expanded = resolver.resolve(
    [
      "2222222222222222222222222222222222222222", # Part of series [c1, c2, c3]
      "1111111111111111111111111111111111111111", # Also part of series [c1, c2, c3] -> should deduplicate
      "4444444444444444444444444444444444444444"  # Standalone commit with no series
    ],
    series_expand: true
  )
  raise "Expanded count mismatch (expected 4: c1, c2, c3, c4)" unless res_expanded.length == 4
  raise "Expanded 0 mismatch" unless res_expanded[0].sha == c1.sha
  raise "Expanded 1 mismatch" unless res_expanded[1].sha == c2.sha
  raise "Expanded 2 mismatch" unless res_expanded[2].sha == c3.sha
  raise "Expanded 3 mismatch" unless res_expanded[3].sha == c4_standalone.sha

  # 4. Test via CLI::Kernel#resolve_commits with opts[:series] = true
  cli = KernelWork::CLI::Kernel.new
  cli.linux = linux
  cli.kernel_source = ks
  cli.lore_series_resolver = mock_series_resolver

  cli_resolved = cli.send(:resolve_commits, {
    commits: [{ type: :sha, value: c2.sha }],
    series: true
  })
  raise "CLI resolve_commits with series: true should expand to 3 commits" unless cli_resolved.length == 3
  raise "CLI expanded commit 0 mismatch" unless cli_resolved[0].sha == c1.sha
  raise "CLI expanded commit 1 mismatch" unless cli_resolved[1].sha == c2.sha
  raise "CLI expanded commit 2 mismatch" unless cli_resolved[2].sha == c3.sha

  # CLI resolve_commits without series should not expand
  cli_resolved_single = cli.send(:resolve_commits, {
    commits: [{ type: :sha, value: c2.sha }]
  })
  raise "CLI resolve_commits without series should keep 1 commit" unless cli_resolved_single.length == 1
  raise "CLI single commit mismatch" unless cli_resolved_single[0].sha == c2.sha
end

puts "Test Case 8 (CommitResolver and CLI::Kernel series resolution and expansion) Passed"

# Test Case 9: difftool config option and --difftool CLI override
raise "difftool default should be meld" unless KernelWork::Config::DEFAULTS[:difftool] == "meld"

orig_difftool_setting = KernelWork.config.settings[:difftool]
begin
  KernelWork.config.settings[:difftool] = nil
  raise "difftool should fall back to meld" unless KernelWork.config.difftool == "meld"

  KernelWork.config.settings[:difftool] = "tmeld"
  raise "difftool should come from config" unless KernelWork.config.difftool == "tmeld"

  [:scp, :git_fixes, :backport_todo, :meld_lastpatch].each do |action|
    KernelWork.config.difftool = nil
    d_parser = OptionParser.new
    KernelWork::CLI::Kernel.set_opts(action, d_parser, { action: action })
    d_parser.parse(["--difftool", "vimdiff"])
    raise "--difftool should override config for #{action}" unless KernelWork.config.difftool == "vimdiff"
  end

  KernelWork.config.difftool = nil
  cve_parser = OptionParser.new
  KernelWork::CLI::CVE::CveAction.set_opts(:apply, cve_parser, { action: :apply, bz_list: [] })
  cve_parser.parse(["--difftool", "kdiff3"])
  raise "--difftool should override config for cve apply" unless KernelWork.config.difftool == "kdiff3"

  # meld_lastpatch must invoke the configured difftool
  TestHelper.with_test_repos do |env|
    ks = env[:kernel_source]
    cmds = []
    ks.define_singleton_method(:last_patch) { "patches.suse/foo.patch" }
    ks.define_singleton_method(:runSystem) { |cmd, **_kw| cmds << cmd; 0 }

    KernelWork.config.difftool = nil
    KernelWork.config.settings[:difftool] = "tmeld"
    ks.meld_lastpatch(env[:linux_dir])
    raise "difftool from config not used: #{cmds[0]}" unless cmds[0].start_with?("tmeld \"patches.suse/foo.patch\" ")

    cmds.clear
    KernelWork.config.difftool = "vimdiff -d"
    ks.meld_lastpatch(env[:linux_dir])
    raise "CLI difftool not used: #{cmds[0]}" unless cmds[0].start_with?("vimdiff -d \"patches.suse/foo.patch\" ")
  end
ensure
  KernelWork.config.settings[:difftool] = orig_difftool_setting
  KernelWork.config.difftool = nil
end

puts "Test Case 9 (difftool config option and --difftool override) Passed"

puts "All CLI unit tests passed successfully!"
