require_relative '../lib/kernel-work'
require 'tempfile'
require 'tmpdir'
require 'stringio'

# Temporary override of File.expand_path for ~/.bugzillarc testing and File.exist? for Makefiles
class << File
  alias_method :orig_expand_path, :expand_path
  def expand_path(path, dir = nil)
    if path == "~/.bugzillarc" && $mock_bugzillarc_path
      $mock_bugzillarc_path
    else
      orig_expand_path(path, dir)
    end
  end

  alias_method :orig_exist?, :exist?
  def exist?(path)
    if path =~ %r{/Makefile$} && !path.include?(".c/")
      true
    else
      orig_exist?(path)
    end
  end
end

module KernelWork
  class TestCve < CLI::CVE::CveAction
    attr_accessor :mocked_git_files
    attr_accessor :bugzilla_mock_proc
    attr_accessor :refresh_called
    attr_accessor :fetch_called
    attr_accessor :mock_fetch_proc

    def initialize
      # Skip standard parent initialization which triggers git branch commands
      @path = "."
      config = KernelWork.config.cve.to_h
      self.cve_tracker = KernelWork::CveTracker.create(config, self)
      bz = BugzillaClient.new(config)

      # Delegate bugzilla client request to our local mock proc
      class << bz
        attr_accessor :test_cve_inst
        def request(path, params = {}, method = :get, body = nil)
          @test_cve_inst.bugzilla_request(path, params, method, body)
        end
      end
      bz.test_cve_inst = self
      self.bugzilla = bz
    end

    def log(level, msg)
      # Suppress logging in tests
    end

    # Mock refresh to avoid running git commands in test environment
    def refresh(opts)
      @refresh_called = true
    end

    # Track and optionally mock fetch
    def fetch(opts)
      @fetch_called = true
      if @mock_fetch_proc
        @mock_fetch_proc.call(opts)
      else
        super
      end
    end

    # Mock bugzilla_request for testing
    def bugzilla_request(path, params = {}, method = :get, body = nil)
      if @bugzilla_mock_proc
        @bugzilla_mock_proc.call(path, params, method, body)
      else
        {}
      end
    end
  end

  class TestLinux < Linux
    attr_accessor :mocked_git_output

    def initialize
      @path = "."
    end

    def runGit(cmd, opts = {}, raise_error = true)
      if cmd.start_with?("diff-tree")
        @mocked_git_output
      else
        ""
      end
    end
  end
end

failures = 0

# --- Test Case 1: Bugzillarc INI parsing ---
Tempfile.create('bugzillarc') do |temp|
  temp.write(<<~INI)
    [apibugzilla.suse.com]
    api_key = MY_SECRET_API_KEY_12345
    other_option = some_value
    
    [another.suse.com]
    api_key = OTHER_KEY
  INI
  temp.flush
  $mock_bugzillarc_path = temp.path

  parsed = KernelWork::BugzillaClient.read_bugzillarc
  expected_section = "apibugzilla.suse.com"
  
  if parsed[expected_section] && parsed[expected_section]["api_key"] == "MY_SECRET_API_KEY_12345"
    puts "Test Case 1 (Bugzillarc Parser) Passed"
  else
    puts "Test Case 1 (Bugzillarc Parser) FAILED!"
    puts "  Expected api_key: 'MY_SECRET_API_KEY_12345'"
    puts "  Got: #{parsed[expected_section].inspect}"
    failures += 1
  end
end

# Reset mock path
$mock_bugzillarc_path = nil

# --- Test Case 1B: BugzillaClient Timeout and Error ---
begin
  # 1. Test default and configured timeout
  default_client = KernelWork::BugzillaClient.new({})
  custom_client = KernelWork::BugzillaClient.new({ bugzilla_timeout: 5 })

  if default_client.timeout != KernelWork::BugzillaClient::DEFAULT_TIMEOUT || custom_client.timeout != 5
    puts "Test Case 1B (BugzillaClient Timeout Config) FAILED!"
    failures += 1
  else
    puts "Test Case 1B (BugzillaClient Timeout Config) Passed"
  end

  # 2. Test Timeout exception mapping
  timeout_client = KernelWork::BugzillaClient.new({ bugzilla_timeout: 3 })
  # Mock Net::HTTP to simulate Net::OpenTimeout
  class << timeout_client
    def request(path, params = {})
      raise KernelWork::BugzillaTimeoutError.new(@timeout)
    end
  end

  begin
    timeout_client.request("bug")
    puts "Test Case 1C (BugzillaTimeoutError Exception) FAILED: Expected BugzillaTimeoutError"
    failures += 1
  rescue KernelWork::BugzillaTimeoutError => e
    if e.message.include?("3 seconds")
      puts "Test Case 1C (BugzillaTimeoutError Exception) Passed"
    else
      puts "Test Case 1C (BugzillaTimeoutError Message) FAILED: Got #{e.message}"
      failures += 1
    end
  end
end

# --- Test Case 1D: BugzillaClient Query Rate Limiting (bugzilla_min_query_delay) ---
begin
  test_1d_passed = true

  delay_client = KernelWork::BugzillaClient.new({
    bugzilla_min_query_delay: 0.05
  })

  mock_inst = Object.new
  def mock_inst.use_ssl=(v); end
  def mock_inst.open_timeout=(v); end
  def mock_inst.read_timeout=(v); end
  def mock_inst.request(req)
    res = Object.new
    def res.code; "200"; end
    def res.body; '{"ok":true}'; end
    res
  end

  orig_net_http_new = Net::HTTP.method(:new)
  Net::HTTP.define_singleton_method(:new) do |host, port|
    mock_inst
  end

  begin
    # First request should NOT delay
    t0 = Time.now
    delay_client.request("test_first")
    first_duration = Time.now - t0
    if first_duration >= 0.04
      puts "Test Case 1D (First request had unexpected delay) FAILED: took #{first_duration}s"
      test_1d_passed = false
    end

    # Second request immediately after should wait ~0.05s
    t1 = Time.now
    delay_client.request("test_second")
    second_duration = Time.now - t1
    if second_duration < 0.04
      puts "Test Case 1D (Second request did not enforce min delay) FAILED: took #{second_duration}s"
      test_1d_passed = false
    end

    # Third request as PUT should also wait ~0.05s
    t2 = Time.now
    delay_client.request("test_third", {}, :put, { test: 1 })
    third_duration = Time.now - t2
    if third_duration < 0.04
      puts "Test Case 1D (PUT request did not enforce min delay) FAILED: took #{third_duration}s"
      test_1d_passed = false
    end

    # Test bugzilla_min_query_delay: 0 disables delay
    zero_delay_client = KernelWork::BugzillaClient.new({
      bugzilla_min_query_delay: 0
    })
    zero_delay_client.request("test_zero_1")
    t3 = Time.now
    zero_delay_client.request("test_zero_2")
    zero_duration = Time.now - t3
    if zero_duration >= 0.04
      puts "Test Case 1D (zero delay client had unexpected delay) FAILED: took #{zero_duration}s"
      test_1d_passed = false
    end
  ensure
    Net::HTTP.define_singleton_method(:new, orig_net_http_new)
  end

  if test_1d_passed
    puts "Test Case 1D (BugzillaClient Rate Limiting) Passed"
  else
    failures += 1
  end
end


# --- Test Case 2: parse_cve_comment comment parsing ---
sample_comments = [
  {
    "text" => "Some random pre-comment text, maybe a greeting."
  },
  {
    "text" => <<~COMMENT
      Security fix for CVE-2026-74712 bsc#1276577 with CVSS 0.0
      = 727e1f569855 ("vdpa/mlx5: Fix buffer length in create_direct_keys()") merged v7.2-rc7~34^2~4
      Fixes: 0071b138d44af ("vdpa/mlx5: Create direct MKEYs in parallel") merged v6.12-rc1~46^2~9
      Link: https://git.kernel.org/linus/727e1f569855df83579edbd73dcb4a0723543a12
      SL-16.0: MANUAL: backport 727e1f569855df83579edbd73dcb4a0723543a12 (Fixes: v6.12)
      SLE15-SP7: MANUAL: backport 727e1f569855df83579edbd73dcb4a0723543a12 (Fixes: 0071b138d44a)
      ACTION NEEDED!
      
      Potential git-fixes for 727e1f569855df83579edbd73dcb4a0723543a12 
      Nothing found
    COMMENT
  }
]

test_cve = KernelWork::TestCve.new
# Call private helper parse_cve_comment
parsed_info = test_cve.send(:parse_cve_comment, sample_comments)

if parsed_info &&
   parsed_info[:cve] == "CVE-2026-74712" &&
   parsed_info[:bug_id] == "1276577" &&
   parsed_info[:mainstream_sha] == "727e1f569855df83579edbd73dcb4a0723543a12" &&
   parsed_info[:distros].length == 2 &&
   parsed_info[:distros][0][:branch] == "SL-16.0" &&
   parsed_info[:distros][1][:branch] == "SLE15-SP7" &&
   parsed_info[:distros][0][:sha] == "727e1f569855df83579edbd73dcb4a0723543a12"

  puts "Test Case 2 (Comment Parser) Passed"
else
  puts "Test Case 2 (Comment Parser) FAILED!"
  puts "  Got parsed info: #{parsed_info.inspect}"
  failures += 1
end


# --- Test Case 3: find_build_subset smart build subtree ---
upstream_mock = KernelWork::TestLinux.new
test_cve.linux = upstream_mock

# Scenario A: Files inside drivers/vdpa/mlx5
upstream_mock.mocked_git_output = <<~FILES
  drivers/vdpa/mlx5/main.c
  drivers/vdpa/mlx5/net.c
FILES

subset_a = test_cve.send(:find_build_subset, "mock_sha")
if subset_a == "drivers/vdpa/mlx5"
  puts "Test Case 3A (Smart Build subset drivers/vdpa/mlx5) Passed"
else
  puts "Test Case 3A FAILED!"
  puts "  Expected: 'drivers/vdpa/mlx5'"
  puts "  Got: #{subset_a.inspect}"
  failures += 1
end

# Scenario B: Files inside drivers/net/ethernet/intel/ice
upstream_mock.mocked_git_output = <<~FILES
  drivers/net/ethernet/intel/ice/ice_main.c
  drivers/net/ethernet/intel/ice/ice_txrx.c
FILES

subset_b = test_cve.send(:find_build_subset, "mock_sha")
if subset_b == "drivers/net/ethernet/intel/ice"
  puts "Test Case 3B (Smart Build subset drivers/net/ethernet/intel/ice) Passed"
else
  puts "Test Case 3B FAILED!"
  puts "  Expected: 'drivers/net/ethernet/intel/ice'"
  puts "  Got: #{subset_b.inspect}"
  failures += 1
end

# Scenario C: Diverse files falling back to nil (full build)
upstream_mock.mocked_git_output = <<~FILES
  drivers/vdpa/mlx5/main.c
  kernel/sched/core.c
FILES

subset_c = test_cve.send(:find_build_subset, "mock_sha")
if subset_c.nil?
  puts "Test Case 3C (Smart Build subset fallback) Passed"
else
  puts "Test Case 3C FAILED!"
  puts "  Expected: nil"
  puts "  Got: #{subset_c.inspect}"
  failures += 1
end


# --- Test Case 5: CveLocalTracker operations ---
Dir.mktmpdir('cve-data') do |dir_path|
  config = {
    data_repo: dir_path,
    tracker_type: "local"
  }
  
  tracker = KernelWork::CveTracker.create(config)
  
  if tracker.is_a?(KernelWork::CveLocalTracker)
    puts "Test Case 5A (Tracker Factory) Passed"
  else
    puts "Test Case 5A (Tracker Factory) FAILED!"
    failures += 1
  end
  
  # Test writing bug
  bug_data = {
    bug_id: "12345",
    cve: "CVE-2026-99999",
    summary: "Test bug",
    branches: {
      "SLE15-SP7": "ToDo"
    }
  }
  
  tracker.write_bug("12345", bug_data)
  
  # Test reading bug
  read_data = tracker.read_bug("12345")
  if read_data && read_data[:cve] == "CVE-2026-99999" && read_data[:branches][:"SLE15-SP7"] == "ToDo"
    puts "Test Case 5B (Local Tracker Read/Write) Passed"
  else
    puts "Test Case 5B (Local Tracker Read/Write) FAILED!"
    puts "  Got: #{read_data.inspect}"
    failures += 1
  end
  
  # Test read_all
  all_cves = tracker.read_all
  if all_cves.length == 1 && all_cves[0][:bug_id] == "12345"
    puts "Test Case 5C (Local Tracker read_all) Passed"
  else
    puts "Test Case 5C (Local Tracker read_all) FAILED!"
    failures += 1
  end

  # Test read_cve
  cve_found = tracker.read_cve("CVE-2026-99999")
  if cve_found && cve_found[:bug_id] == "12345" && cve_found[:cve] == "CVE-2026-99999"
    puts "Test Case 5E (Local Tracker read_cve) Passed"
  else
    puts "Test Case 5E (Local Tracker read_cve) FAILED!"
    puts "  Got: #{cve_found.inspect}"
    failures += 1
  end

  # Test read_cve not found
  begin
    tracker.read_cve("CVE-2026-00000")
    puts "Test Case 5F (Local Tracker read_cve missing) FAILED: Expected BugNotFoundError"
    failures += 1
  rescue KernelWork::BugNotFoundError
    puts "Test Case 5F (Local Tracker read_cve missing) Passed"
  rescue => e
    puts "Test Case 5F (Local Tracker read_cve missing) FAILED: Got #{e.class}"
    failures += 1
  end
  
  # Test delete_all
  tracker.delete_all
  if tracker.read_all.empty?
    puts "Test Case 5D (Local Tracker delete_all) Passed"
  else
    puts "Test Case 5D (Local Tracker delete_all) FAILED!"
    failures += 1
  end
end


# --- Test Case 6: Safe Merge fetch simulation ---
Dir.mktmpdir('cve-data-merge') do |dir_path|
  # Save original config
  orig_config = KernelWork.config.settings[:cve]
  
  KernelWork.config.settings[:cve] = {
    bugzilla_url: "https://apibugzilla.suse.com",
    bugzilla_user: "tester@suse.com",
    data_repo: dir_path,
    tracker_type: "local"
  }
  
  test_cve = KernelWork::TestCve.new
  
  # Set up bugzilla mock block
  test_cve.bugzilla_mock_proc = Proc.new do |path, params|
    if path == "bug"
      { "bugs" => [ { "id" => 12345, "status" => "CONFIRMED", "summary" => "CVE-2026-99999: kernel: fix bug" } ] }
    elsif path == "bug/12345/comment"
      {
        "bugs" => {
          "12345" => {
            "comments" => [
              { "text" => "Security fix for CVE-2026-99999 bsc#12345\nSLE15-SP7: AUTO: backport 727e1f569855\n" }
            ]
          }
        }
      }
    end
  end
  
  # 1. First fetch - should create the file with status 'ToDo'
  test_cve.fetch({})
  
  tracker = KernelWork::CveTracker.create(KernelWork.config.cve.to_h)
  read_data = tracker.read_bug("12345")
  
  if read_data && read_data[:branches] && read_data[:branches][:"SLE15-SP7"] == "ToDo"
    puts "Test Case 6A (First Fetch - Create) Passed"
  else
    puts "Test Case 6A (First Fetch - Create) FAILED!"
    puts "  Got: #{read_data.inspect}"
    failures += 1
  end
  
  # 2. Modify status locally to 'Applied'
  if read_data
    read_data[:branches][:"SLE15-SP7"] = "Applied"
    tracker.write_bug("12345", read_data)
  end
  
  # 3. Second fetch - should safe merge and preserve 'Applied'
  test_cve.fetch({})
  
  read_data_after = tracker.read_bug("12345")
  if read_data_after && read_data_after[:branches] && read_data_after[:branches][:"SLE15-SP7"] == "Applied"
    puts "Test Case 6B (Second Fetch - Safe Merge) Passed"
  else
    puts "Test Case 6B (Second Fetch - Safe Merge) FAILED!"
    puts "  Got: #{read_data_after.inspect}"
    failures += 1
  end
  
  # Restore config
  KernelWork.config.settings[:cve] = orig_config
end


# --- Test Case 7: Status command filtering and display ---
Dir.mktmpdir('cve-data-status') do |dir_path|
  # Save original config
  orig_config = KernelWork.config.settings[:cve]
  
  KernelWork.config.settings[:cve] = {
    bugzilla_url: "https://apibugzilla.suse.com",
    bugzilla_user: "tester@suse.com",
    data_repo: dir_path,
    tracker_type: "local"
  }
  
  tracker = KernelWork::CveTracker.create(KernelWork.config.cve.to_h)
  
  # 1. Write a matching bug (active status 'ToDo')
  tracker.write_bug("12345", {
    bug_id: "12345",
    cve: "CVE-2026-00001",
    summary: "First bug description",
    branches: {
      "SLE15-SP7": "ToDo"
    }
  })
  
  # 2. Write a bug with reassigned status (should be filtered out)
  tracker.write_bug("12346", {
    bug_id: "12346",
    cve: "CVE-2026-00002",
    summary: "Second bug description",
    branches: {
      "SLE15-SP7": "Reassigned"
    }
  })
  
  # 3. Write a bug with empty status (should be filtered out)
  tracker.write_bug("12347", {
    bug_id: "12347",
    cve: "CVE-2026-00003",
    summary: "Third bug description",
    branches: {
      "SLE15-SP7": ""
    }
  })

  # 4. Write a bug with another active status ('Applied')
  tracker.write_bug("12348", {
    bug_id: "12348",
    cve: "CVE-2026-00004",
    summary: "Fourth bug description",
    branches: {
      "SLE15-SP6-LTSS": "Applied"
    }
  })
  
  test_cve = KernelWork::TestCve.new
  
  # Capture puts output
  captured_output = []
  original_stdout = $stdout
  begin
    # Redirect stdout to capture puts statements
    $stdout = StringIO.new
    test_cve.status({})
    captured_output = $stdout.string.split("\n")
  ensure
    $stdout = original_stdout
  end
  
  # Validate that only CVE-2026-00001 and CVE-2026-00004 are outputted
  has_cve1 = captured_output.any? { |line| line.include?("CVE-2026-00001") }
  has_cve2 = captured_output.any? { |line| line.include?("CVE-2026-00002") }
  has_cve3 = captured_output.any? { |line| line.include?("CVE-2026-00003") }
  has_cve4 = captured_output.any? { |line| line.include?("CVE-2026-00004") }
  
  if has_cve1 && !has_cve2 && !has_cve3 && has_cve4
    puts "Test Case 7 (Status Filter & Output) Passed"
  else
    puts "Test Case 7 (Status Filter & Output) FAILED!"
    puts "  Captured output lines: #{captured_output.inspect}"
    failures += 1
  end
  
  # Restore config
  KernelWork.config.settings[:cve] = orig_config
end


# --- Test Case 8: CveRestTracker operations with Mocked HTTP ---
begin
  # 1. Create a CveRestTracker instance
  config_rest = {
    tracker_type: "rest",
    tracker_url: "http://localhost:4567/"
  }
  rest_tracker = KernelWork::CveTracker.create(config_rest)

  # 2. Mock Net::HTTP and Net::HTTP#request to simulate a REST API
  class << Net::HTTP
    alias_method :orig_get_response, :get_response
    attr_accessor :mock_responses

    def get_response(uri)
      if @mock_responses && @mock_responses[:get] && @mock_responses[:get][uri.to_s]
        @mock_responses[:get][uri.to_s]
      else
        orig_get_response(uri)
      end
    end
  end

  class MockHttpResponse
    attr_reader :code, :body, :message

    def initialize(code, body, message = "OK")
      @code = code.to_s
      @body = body
      @message = message
    end

    def is_a?(klass)
      if klass == Net::HTTPSuccess
        @code.start_with?("2")
      else
        super
      end
    end
  end

  # Setup our mocks for GET
  Net::HTTP.mock_responses = {
    get: {
      "http://localhost:4567/cves" => MockHttpResponse.new(200, '[{"bug_id":"12345","cve":"CVE-2026-99999"}]'),
      "http://localhost:4567/cves/12345" => MockHttpResponse.new(200, '{"bug_id":"12345","cve":"CVE-2026-99999"}'),
      "http://localhost:4567/cves/99999" => MockHttpResponse.new(404, '{"error":"not found"}', "Not Found")
    }
  }

  # Setup mock for instance-level request method (PUT and DELETE)
  class MockHttpInstance
    attr_accessor :use_ssl
    attr_reader :last_request

    def initialize(host, port)
      @host = host
      @port = port
    end

    def request(req)
      @last_request = req
      case req.method
      when "PUT"
        if req.path == "/cves/12345"
          MockHttpResponse.new(200, '{"success":true}')
        else
          MockHttpResponse.new(500, '{"error":"failed"}')
        end
      when "DELETE"
        if req.path == "/cves"
          MockHttpResponse.new(200, '{"success":true}')
        elsif req.path == "/cves/12345"
          MockHttpResponse.new(200, '{"success":true}')
        else
          MockHttpResponse.new(500, '{"error":"failed"}')
        end
      else
        MockHttpResponse.new(404, '{"error":"not found"}')
      end
    end
  end

  class << Net::HTTP
    alias_method :orig_new, :new
    attr_accessor :mock_instance

    def new(host, port)
      if @mock_instance
        @mock_instance
      else
        orig_new(host, port)
      end
    end
  end

  mock_inst = MockHttpInstance.new("localhost", 4567)
  Net::HTTP.mock_instance = mock_inst

  # 3. Perform CveRestTracker tests
  # Test read_all
  all_cves = rest_tracker.read_all
  test_8a_passed = (all_cves.length == 1 && all_cves[0][:bug_id] == "12345")

  # Test read_bug (exist)
  bug_data = rest_tracker.read_bug("12345")
  test_8b_passed = (bug_data && bug_data[:cve] == "CVE-2026-99999")

  # Test read_bug (404)
  begin
    rest_tracker.read_bug("99999")
    test_8c_passed = false
  rescue KernelWork::BugNotFoundError
    test_8c_passed = true
  end

  # Test write_bug
  rest_tracker.write_bug("12345", { bug_id: "12345", cve: "CVE-2026-99999" })
  test_8d_passed = (mock_inst.last_request && mock_inst.last_request.method == "PUT" && mock_inst.last_request.path == "/cves/12345")

  # Test delete_all
  rest_tracker.delete_all
  test_8e_passed = (mock_inst.last_request && mock_inst.last_request.method == "DELETE" && mock_inst.last_request.path == "/cves")

  # Test delete_bug
  rest_tracker.delete_bug("12345")
  test_8f_passed = (mock_inst.last_request && mock_inst.last_request.method == "DELETE" && mock_inst.last_request.path == "/cves/12345")

  if test_8a_passed && test_8b_passed && test_8c_passed && test_8d_passed && test_8e_passed && test_8f_passed
    puts "Test Case 8 (CveRestTracker client operations with Mocked HTTP) Passed"
  else
    puts "Test Case 8 (CveRestTracker client operations with Mocked HTTP) FAILED!"
    puts "  8a (read_all): #{test_8a_passed ? "Pass" : "FAIL"}"
    puts "  8b (read_bug): #{test_8b_passed ? "Pass" : "FAIL"}"
    puts "  8c (read_missing): #{test_8c_passed ? "Pass" : "FAIL"}"
    puts "  8d (write_bug): #{test_8d_passed ? "Pass" : "FAIL"}"
    puts "  8e (delete_all): #{test_8e_passed ? "Pass" : "FAIL"}"
    puts "  8f (delete_bug): #{test_8f_passed ? "Pass" : "FAIL"}"
    failures += 1
  end

ensure
  # Restore mocked Net::HTTP methods
  class << Net::HTTP
    if method_defined?(:orig_get_response)
      alias_method :get_response, :orig_get_response
      remove_method :orig_get_response
    end
    if method_defined?(:orig_new)
      alias_method :new, :orig_new
      remove_method :orig_new
    end
    remove_method :mock_responses if respond_to?(:mock_responses)
    remove_method :mock_responses= if respond_to?(:mock_responses=)
    remove_method :mock_instance if respond_to?(:mock_instance)
    remove_method :mock_instance= if respond_to?(:mock_instance=)
  end
end


# --- Test Case 9: Drop reassigned/resolved bugs from cache ---
Dir.mktmpdir('cve-data-drop') do |dir_path|
  # Save original config
  orig_config = KernelWork.config.settings[:cve]

  KernelWork.config.settings[:cve] = {
    bugzilla_url: "https://apibugzilla.suse.com",
    bugzilla_user: "tester@suse.com",
    data_repo: dir_path,
    tracker_type: "local"
  }

  tracker = KernelWork::CveTracker.create(KernelWork.config.cve.to_h)

  # Write two bugs initially
  tracker.write_bug("12345", {
    bug_id: "12345",
    cve: "CVE-2026-99999",
    summary: "Active bug",
    branches: { "SLE15-SP7": "ToDo" }
  })

  tracker.write_bug("12346", {
    bug_id: "12346",
    cve: "CVE-2026-88888",
    summary: "Reassigned bug",
    branches: { "SLE15-SP7": "ToDo" }
  })

  test_cve = KernelWork::TestCve.new

  # Mock Bugzilla to only return bug 12345 (bug 12346 is reassigned/resolved)
  test_cve.bugzilla_mock_proc = Proc.new do |path, params|
    if path == "bug"
      { "bugs" => [ { "id" => 12345, "status" => "CONFIRMED", "summary" => "CVE-2026-99999: kernel: active bug" } ] }
    elsif path == "bug/12345/comment"
      {
        "bugs" => {
          "12345" => {
            "comments" => [
              { "text" => "Security fix for CVE-2026-99999 bsc#12345\nSLE15-SP7: AUTO: backport 727e1f569855\n" }
            ]
          }
        }
      }
    end
  end

  # Perform fetch - this should trigger the cleanup of 12346
  test_cve.fetch({})

  # Verify bug 12345 still exists
  has_bug1 = false
  begin
    tracker.read_bug("12345")
    has_bug1 = true
  rescue KernelWork::BugNotFoundError
  end

  # Verify bug 12346 was dropped
  has_bug2 = false
  begin
    tracker.read_bug("12346")
    has_bug2 = true
  rescue KernelWork::BugNotFoundError
  end

  if has_bug1 && !has_bug2
    puts "Test Case 9 (Drop Reassigned Bugs from Cache) Passed"
  else
    puts "Test Case 9 (Drop Reassigned Bugs from Cache) FAILED!"
    puts "  has_bug1 (12345, should be true): #{has_bug1}"
    puts "  has_bug2 (12346, should be false): #{has_bug2}"
    failures += 1
  end

  # Restore config
  KernelWork.config.settings[:cve] = orig_config
end


# --- Test Case 10: CVE Class Model Methods ---
begin
  mock_tracker = Object.new
  def mock_tracker.write_bug(bug_id, data)
    # No-op
  end

  cve_obj = KernelWork::CVE.new(
    bug_id: "98765",
    cve: "CVE-2026-12345",
    summary: "Test CVE model behavior",
    fix_sha: "abcd1234efgh",
    distros: [
      { branch: "SLE15-SP7", sha: "abcd1234efgh" }
    ],
    branches: {
      "SLE15-SP7": KernelWork::CVE::STATE_TODO,
      "SLE15-SP6": KernelWork::CVE::STATE_REASSIGNED,
      "SLE15-SP5": ""
    },
    tracker: mock_tracker
  )

  test_10_passed = true

  # Test get_status
  if cve_obj.get_status("SLE15-SP7") != KernelWork::CVE::STATE_TODO
    puts "  10a (get_status) FAILED"
    test_10_passed = false
  end

  # Test set_status
  cve_obj.set_status("SLE15-SP7", KernelWork::CVE::STATE_APPLIED)
  if cve_obj.get_status("SLE15-SP7") != KernelWork::CVE::STATE_APPLIED
    puts "  10b (set_status) FAILED"
    test_10_passed = false
  end

  # Test active_branches
  active_br = cve_obj.active_branches
  if active_br.keys != [:"SLE15-SP7"] || active_br[:"SLE15-SP7"] != KernelWork::CVE::STATE_APPLIED
    puts "  10c (active_branches) FAILED: Got #{active_br.inspect}"
    test_10_passed = false
  end

  # Test all_merged?
  if cve_obj.all_merged?
    puts "  10d (all_merged? negative) FAILED"
    test_10_passed = false
  end

  cve_obj.set_status("SLE15-SP7", KernelWork::CVE::STATE_MERGED)
  if !cve_obj.all_merged?
    puts "  10e (all_merged? positive) FAILED"
    test_10_passed = false
  end

  # Test all_merged? with STATE_BLACKLISTED
  cve_obj.set_status("SLE15-SP7", KernelWork::CVE::STATE_BLACKLISTED)
  if !cve_obj.all_merged?
    puts "  10e2 (all_merged? with blacklisted positive) FAILED"
    test_10_passed = false
  end

  # Test hash compatibility reader []
  if cve_obj[:bug_id] != "98765" || cve_obj[:cve] != "CVE-2026-12345"
    puts "  10f (hash reader compatibility) FAILED"
    test_10_passed = false
  end

  # Test serialization
  h = cve_obj.to_h
  if h[:bug_id] != "98765" || h[:branches][:"SLE15-SP7"] != KernelWork::CVE::STATE_BLACKLISTED
    puts "  10g (serialization to_h) FAILED"
    test_10_passed = false
  end

  # Test normalization in set_status
  cve_obj.set_status("SLE15-SP7", "applied")
  if cve_obj.get_status("SLE15-SP7") != KernelWork::CVE::STATE_APPLIED
    puts "  10h (status normalization in set_status) FAILED"
    test_10_passed = false
  end

  # Test colour helper
  if KernelWork::CVE.colour(KernelWork::CVE::STATE_TODO) != "ToDo".red.bold ||
     KernelWork::CVE.colour(KernelWork::CVE::STATE_MERGED) != "Merged".green ||
     KernelWork::CVE.colour(KernelWork::CVE::STATE_APPLIED) != "Applied".brown ||
     KernelWork::CVE.colour(KernelWork::CVE::STATE_BLACKLISTED) != "Blacklisted".gray ||
     KernelWork::CVE.colour(KernelWork::CVE::STATE_PUSHED) != "Pushed".blue ||
     KernelWork::CVE.colour(KernelWork::CVE::STATE_TODO, "Custom") != "Custom".red.bold ||
     cve_obj.colour(KernelWork::CVE::STATE_MERGED, "Custom") != "Custom".green ||
     cve_obj.color(KernelWork::CVE::STATE_APPLIED, "Custom") != "Custom".brown ||
     cve_obj.colour(KernelWork::CVE::STATE_BLACKLISTED, "Custom") != "Custom".gray
    puts "  10i (colour methods) FAILED"
    test_10_passed = false
  end

  # Test copy method
  copy_target = KernelWork::CVE.new
  copy_target.copy(cve_obj)
  if copy_target.bug_id != cve_obj.bug_id || copy_target.get_status("SLE15-SP7") != KernelWork::CVE::STATE_APPLIED
    puts "  10j (copy method) FAILED"
    test_10_passed = false
  end

  # Test reload & atomic read-modify-write in set_status
  store = {
    "98765" => KernelWork::CVE.new(
      bug_id: "98765",
      cve: "CVE-2026-12345",
      branches: { "SLE15-SP7": KernelWork::CVE::STATE_TODO, "SLE15-SP6": KernelWork::CVE::STATE_TODO }
    )
  }
  storage_tracker = Object.new
  storage_tracker.define_singleton_method(:read_bug) { |id| store[id] }
  storage_tracker.define_singleton_method(:write_bug) { |id, data| store[id] = data.is_a?(KernelWork::CVE) ? data : KernelWork::CVE.new(data) }

  worker1_cve = KernelWork::CVE.from_h(storage_tracker, store["98765"].to_h)
  worker2_cve = KernelWork::CVE.from_h(storage_tracker, store["98765"].to_h)

  # Worker 1 updates SLE15-SP7
  worker1_cve.set_status("SLE15-SP7", KernelWork::CVE::STATE_APPLIED)
  # Worker 2 updates SLE15-SP6 without explicit reload call - set_status should auto-reload latest
  worker2_cve.set_status("SLE15-SP6", KernelWork::CVE::STATE_MERGED)

  final_bug = storage_tracker.read_bug("98765")
  if final_bug.get_status("SLE15-SP7") != KernelWork::CVE::STATE_APPLIED ||
     final_bug.get_status("SLE15-SP6") != KernelWork::CVE::STATE_MERGED
    puts "  10k (atomic read-modify-write / reload in set_status) FAILED: Got #{final_bug.branches.inspect}"
    test_10_passed = false
  end

  if test_10_passed
    puts "Test Case 10 (CVE Model Class Methods) Passed"
  else
    failures += 1
  end
end


# --- Test Case 11: VALID_STATES and InvalidCveStateError Validation ---
begin
  test_11_passed = true

  # 1. Check VALID_STATES dynamically contains all STATE_* constants
  expected_states = [
    KernelWork::CVE::STATE_TODO,
    KernelWork::CVE::STATE_APPLIED,
    KernelWork::CVE::STATE_PUSHED,
    KernelWork::CVE::STATE_MERGED,
    KernelWork::CVE::STATE_BLACKLISTED,
    KernelWork::CVE::STATE_REASSIGNED
  ]

  if KernelWork::CVE::VALID_STATES.sort != expected_states.sort
    puts "  11a (VALID_STATES dynamic content) FAILED: Got #{KernelWork::CVE::VALID_STATES.inspect}"
    test_11_passed = false
  end

  if KernelWork::CVE::MAX_STATE_LEN != "Blacklisted".length
    puts "  11a2 (MAX_STATE_LEN) FAILED: Got #{KernelWork::CVE::MAX_STATE_LEN.inspect}"
    test_11_passed = false
  end

  # 2. Test validate_state! normalization and error
  if KernelWork::CVE.validate_state!("  todo  ") != KernelWork::CVE::STATE_TODO ||
     KernelWork::CVE.validate_state!(:merged) != KernelWork::CVE::STATE_MERGED ||
     KernelWork::CVE.validate_state!("blacklisted") != KernelWork::CVE::STATE_BLACKLISTED ||
     KernelWork::CVE.validate_state!("") != "" ||
     KernelWork::CVE.validate_state!(nil) != ""
    puts "  11b (validate_state! normalization) FAILED"
    test_11_passed = false
  end

  begin
    KernelWork::CVE.validate_state!("InvalidState")
    puts "  11c (validate_state! unknown error expected) FAILED"
    test_11_passed = false
  rescue KernelWork::InvalidCveStateError => e
    # Expected
  end

  # 3. Test constructor validation
  begin
    KernelWork::CVE.new(
      bug_id: "123",
      branches: { "SLE15-SP7": "BogusState" }
    )
    puts "  11d (CVE.new unknown state error expected) FAILED"
    test_11_passed = false
  rescue KernelWork::InvalidCveStateError
    # Expected
  end

  # 4. Test set_status validation
  cve_test = KernelWork::CVE.new(bug_id: "123")
  begin
    cve_test.set_status("SLE15-SP7", "UnknownState")
    puts "  11e (set_status unknown state error expected) FAILED"
    test_11_passed = false
  rescue KernelWork::InvalidCveStateError
    # Expected
  end

  if test_11_passed
    puts "Test Case 11 (VALID_STATES & State Validation) Passed"
  else
    failures += 1
  end
end


# --- Test Case 12: Terminal Hyperlinks and String#hyperlink ---
begin
  test_12_passed = true

  # 1. Test String#hyperlink
  orig_tty = String.class_variable_get(:@@is_a_tty) rescue nil
  begin
    # Test nil/empty url
    if "test".hyperlink(nil) != "test" || "test".hyperlink("") != "test"
      puts "  12a (nil/empty url returns self) FAILED"
      test_12_passed = false
    end

    # Test non-TTY
    String.class_variable_set(:@@is_a_tty, false)
    if "test".hyperlink("https://example.com") != "test"
      puts "  12b (non-TTY returns unmodified self) FAILED"
      test_12_passed = false
    end

    # Test TTY
    String.class_variable_set(:@@is_a_tty, true)
    expected_link = "\e]8;;https://example.com\e\\test\e]8;;\e\\"
    if "test".hyperlink("https://example.com") != expected_link
      puts "  12c (TTY returns OSC 8 sequence) FAILED"
      test_12_passed = false
    end
  ensure
    String.class_variable_set(:@@is_a_tty, orig_tty)
  end

  # 2. Test KernelWork.config.hyperlinks
  if KernelWork.config.hyperlinks != true
    puts "  12d (config.hyperlinks default is true) FAILED"
    test_12_passed = false
  end

  # 3. Test CVE#bugzilla_url
  cve_with_both = KernelWork::CVE.new(bug_id: "12345", cve: "CVE-2026-00001")
  if cve_with_both.bugzilla_url != "https://bugzilla.suse.com/show_bug.cgi?id=12345"
    puts "  12e (CVE#bugzilla_url with bug_id) FAILED: Got #{cve_with_both.bugzilla_url}"
    test_12_passed = false
  end

  cve_only = KernelWork::CVE.new(cve: "CVE-2026-00002")
  if cve_only.bugzilla_url != "https://bugzilla.suse.com/show_bug.cgi?id=CVE-2026-00002"
    puts "  12f (CVE#bugzilla_url fallback to cve) FAILED: Got #{cve_only.bugzilla_url}"
    test_12_passed = false
  end

  if cve_with_both.bugzilla_url("https://custom.bz.org/") != "https://custom.bz.org/show_bug.cgi?id=12345"
    puts "  12g (CVE#bugzilla_url with custom base) FAILED"
    test_12_passed = false
  end

  cve_empty = KernelWork::CVE.new
  if cve_empty.bugzilla_url != nil
    puts "  12h (CVE#bugzilla_url empty returns nil) FAILED"
    test_12_passed = false
  end

  # 4. Test CveAction#status with hyperlinks enabled vs disabled
  Dir.mktmpdir("test_cve_hyperlinks") do |dir_path|
    test_cfg = KernelWork.config.cve.to_h.merge({
      tracker_type: "local",
      data_repo: dir_path
    })
    test_cve_inst = KernelWork::TestCve.new
    tracker = KernelWork::CveTracker.create(test_cfg, test_cve_inst)
    test_cve_inst.cve_tracker = tracker
    tracker.write_bug("12345", {
      bug_id: "12345",
      cve: "CVE-2026-00001",
      summary: "First bug description",
      branches: { "SLE15-SP7": "ToDo" }
    })

    orig_stdout = $stdout
    orig_config_hyperlinks = KernelWork.config.settings[:hyperlinks]
    begin
      String.class_variable_set(:@@is_a_tty, true)

      # 4a. Enabled (default config + TTY)
      $stdout = StringIO.new
      test_cve_inst.status({})
      output_enabled = $stdout.string
      $stdout = orig_stdout
      unless output_enabled.include?("\e]8;;https://bugzilla.suse.com/show_bug.cgi?id=")
        puts "  12i (status output contains hyperlinks when enabled) FAILED"
        test_12_passed = false
      end

      # 4b. Disabled via opts[:hyperlinks] = false
      $stdout = StringIO.new
      test_cve_inst.status({ hyperlinks: false })
      output_opts_disabled = $stdout.string
      $stdout = orig_stdout
      if output_opts_disabled.include?("\e]8;;")
        puts "  12j (status output contains no hyperlinks when opts[:hyperlinks] = false) FAILED"
        test_12_passed = false
      end

      # 4c. Disabled via global config
      KernelWork.config.settings[:hyperlinks] = false
      $stdout = StringIO.new
      test_cve_inst.status({})
      output_cfg_disabled = $stdout.string
      $stdout = orig_stdout
      if output_cfg_disabled.include?("\e]8;;")
        puts "  12k (status output contains no hyperlinks when config.hyperlinks is false) FAILED"
        test_12_passed = false
      end

      # 4d. opts[:hyperlinks] = true overrides global config false
      $stdout = StringIO.new
      test_cve_inst.status({ hyperlinks: true })
      output_override = $stdout.string
      $stdout = orig_stdout
      unless output_override.include?("\e]8;;https://bugzilla.suse.com/show_bug.cgi?id=")
        puts "  12l (status output overrides config.hyperlinks when opts[:hyperlinks] = true) FAILED"
        test_12_passed = false
      end
    ensure
      $stdout = orig_stdout
      String.class_variable_set(:@@is_a_tty, orig_tty)
      KernelWork.config.settings[:hyperlinks] = orig_config_hyperlinks
    end
  end

  if test_12_passed
    puts "Test Case 12 (Terminal Hyperlinks & String#hyperlink) Passed"
  else
    failures += 1
  end
end


# --- Test Case 13: BugzillaClient PUT / update_bug ---
begin
  test_13_passed = true

  # 1. Test update_bug sends a PUT request with proper payload and headers
  client = KernelWork::BugzillaClient.new({
    bugzilla_url: "https://apibugzilla.suse.com",
    bugzilla_api_key: "MY_TEST_KEY",
    bugzilla_min_query_delay: 0
  })

  class MockBzHttpInstance
    attr_accessor :use_ssl, :open_timeout, :read_timeout
    attr_reader :last_request
    attr_accessor :response_code, :response_body

    def initialize(host, port)
      @host = host
      @port = port
      @response_code = "200"
      @response_body = '{"bugs":[{"id":12345,"changes":{}}]}'
    end

    def request(req)
      @last_request = req
      mock_res = Object.new
      code_str = @response_code
      body_str = @response_body
      mock_res.define_singleton_method(:code) { code_str }
      mock_res.define_singleton_method(:body) { body_str }
      mock_res
    end
  end

  class << Net::HTTP
    alias_method :orig_bz_new, :new
    attr_accessor :mock_bz_instance

    def new(host, port)
      if @mock_bz_instance
        @mock_bz_instance
      else
        orig_bz_new(host, port)
      end
    end
  end

  mock_bz = MockBzHttpInstance.new("apibugzilla.suse.com", 443)
  Net::HTTP.mock_bz_instance = mock_bz

  begin
    res = client.update_bug("12345", {
      assigned_to: "kernel-security-sentinel@lists.suse.com",
      comment: {
        body: "Merged",
        is_private: true
      }
    })

    req = mock_bz.last_request
    unless req && req.is_a?(Net::HTTP::Put)
      puts "  13a (update_bug executes Net::HTTP::Put) FAILED"
      test_13_passed = false
    end

    if req && req['Content-Type'] != 'application/json'
      puts "  13b (update_bug sets Content-Type to application/json) FAILED"
      test_13_passed = false
    end

    if req && req['X-BUGZILLA-API-KEY'] != 'MY_TEST_KEY'
      puts "  13c (update_bug sets X-BUGZILLA-API-KEY) FAILED"
      test_13_passed = false
    end

    if req && req.path !~ %r{/rest/bug/12345(\?.*api_key=MY_TEST_KEY)?}
      puts "  13d (update_bug sends request to /rest/bug/12345) FAILED"
      test_13_passed = false
    end

    parsed_body = req ? JSON.parse(req.body) : {}
    if parsed_body["assigned_to"] != "kernel-security-sentinel@lists.suse.com" ||
       parsed_body.dig("comment", "body") != "Merged" ||
       parsed_body.dig("comment", "is_private") != true
      puts "  13e (update_bug payload contains assigned_to and private comment) FAILED: Got #{req.body}"
      test_13_passed = false
    end

    # 2. Test error response triggers BugzillaError
    mock_bz.response_code = "400"
    mock_bz.response_body = '{"message":"Bad request"}'

    error_raised = false
    begin
      client.update_bug("12345", { assigned_to: "someone@suse.com" })
    rescue KernelWork::BugzillaError => e
      error_raised = true
    end

    unless error_raised
      puts "  13f (update_bug raises BugzillaError on HTTP 400) FAILED"
      test_13_passed = false
    end
  ensure
    class << Net::HTTP
      if method_defined?(:orig_bz_new)
        alias_method :new, :orig_bz_new
        remove_method :orig_bz_new
      end
      remove_method :mock_bz_instance if respond_to?(:mock_bz_instance)
      remove_method :mock_bz_instance= if respond_to?(:mock_bz_instance=)
    end
  end

  if test_13_passed
    puts "Test Case 13 (BugzillaClient#update_bug and PUT requests) Passed"
  else
    failures += 1
  end
end


# --- Test Case 14: kernel cve reassign ---
Dir.mktmpdir("test_cve_reassign") do |tmpdir|
  test_14_passed = true

  # 1. Test configuration defaults
  cfg = KernelWork.config.cve.to_h
  if cfg[:reassign_to] != "kernel-security-sentinel@lists.suse.com"
    puts "  14a (default config reassign_to) FAILED: Got #{cfg[:reassign_to]}"
    test_14_passed = false
  end
  if cfg[:reassign_comment] != "Merged"
    puts "  14b (default config reassign_comment) FAILED: Got #{cfg[:reassign_comment]}"
    test_14_passed = false
  end

  # Setup temporary tracker
  test_cfg = cfg.merge({
    tracker_type: "local",
    data_repo: tmpdir
  })

  test_cve = KernelWork::TestCve.new
  # Replace tracker with tmpdir tracker
  tracker = KernelWork::CveTracker.create(test_cfg, test_cve)
  test_cve.cve_tracker = tracker

  # Seed 3 bugs:
  # Bug 101: Fully merged/resolved across all target branches (using Merged and Blacklisted)
  tracker.write_bug("101", {
    bug_id: "101",
    cve: "CVE-2026-0101",
    summary: "Merged bug",
    fix_sha: "abcd1234ef01",
    branches: { "SLE15-SP4": "Merged", "SLE15-SP5": "Blacklisted" }
  })

  # Bug 102: Partially merged (SLE15-SP4: Merged, SLE15-SP5: ToDo)
  tracker.write_bug("102", {
    bug_id: "102",
    cve: "CVE-2026-0102",
    summary: "Partially merged bug",
    branches: { "SLE15-SP4": "Merged", "SLE15-SP5": "ToDo" }
  })

  # Bug 103: Single branch, fully merged
  tracker.write_bug("103", {
    bug_id: "103",
    cve: "CVE-2026-0103",
    summary: "Another merged bug",
    branches: { "SLE15-SP5": "Merged" }
  })

  # Track Bugzilla updates
  reassigned_calls = []
  test_cve.bugzilla_mock_proc = Proc.new do |path, params, method, body|
    reassigned_calls << { path: path, params: params, method: method, body: body }
    { "bugs" => [{ "id" => path.split("/").last.to_i }] }
  end

  # 2. Test interactive decline ('n')
  class << test_cve
    attr_accessor :confirm_answer
    def confirm(opts, msg)
      @confirm_answer || 'y'
    end
  end
  test_cve.mock_fetch_proc = Proc.new { |opts| 0 }
  test_cve.confirm_answer = 'n'
  test_cve.fetch_called = false

  test_cve.reassign({})

  unless test_cve.fetch_called
    puts "  14c (reassign calls fetch) FAILED"
    test_14_passed = false
  end

  unless reassigned_calls.empty?
    puts "  14d (declined reassign does not call Bugzilla) FAILED"
    test_14_passed = false
  end

  # Ensure all bugs still exist in tracker
  if tracker.read_all.length != 3
    puts "  14e (declined reassign does not delete bugs) FAILED"
    test_14_passed = false
  end

  # Test dry-run: lists commits/bugs without confirmation and without updating Bugzilla
  dry_run_output = []
  orig_stdout = $stdout
  begin
    $stdout = StringIO.new
    test_cve.confirm_answer = 'n' # Even if confirm_answer is 'n', dry-run shouldn't ask
    test_cve.fetch_called = false
    test_cve.reassign({ dry_run: true })
    dry_run_output = $stdout.string.split("\n")
  ensure
    $stdout = orig_stdout
  end

  unless test_cve.fetch_called
    puts "  14-dry1 (reassign --dry-run calls fetch) FAILED"
    test_14_passed = false
  end

  unless reassigned_calls.empty?
    puts "  14-dry2 (reassign --dry-run does not call Bugzilla) FAILED"
    test_14_passed = false
  end

  unless tracker.read_all.length == 3
    puts "  14-dry3 (reassign --dry-run does not modify tracker) FAILED"
    test_14_passed = false
  end

  has_101 = dry_run_output.any? { |l| l.include?("abcd1234ef01") && l.include?("CVE-2026-0101") && l.include?("bsc#101") }
  has_103 = dry_run_output.any? { |l| l.include?("CVE-2026-0103") && l.include?("bsc#103") }
  has_102 = dry_run_output.any? { |l| l.include?("102") }

  unless has_101 && has_103 && !has_102
    puts "  14-dry4 (reassign --dry-run lists merged commits/bugs and excludes incomplete) FAILED: Got #{dry_run_output.inspect}"
    test_14_passed = false
  end

  # Test --no-fetch skips calling fetch
  test_cve.fetch_called = false
  test_cve.confirm_answer = 'n'
  test_cve.reassign({ fetch: false })
  if test_cve.fetch_called
    puts "  14-nofetch (reassign --no-fetch skips calling fetch) FAILED"
    test_14_passed = false
  end

  # 3. Test successful reassign with default flags
  test_cve.confirm_answer = 'y'
  reassigned_calls.clear
  test_cve.reassign({})

  # Should have called Bugzilla for 101 and 103, but NOT 102
  called_ids = reassigned_calls.map { |c| c[:path] }
  unless called_ids == ["bug/101", "bug/103"]
    puts "  14f (reassign only targeted fully merged bugs) FAILED: Got #{called_ids.inspect}"
    test_14_passed = false
  end

  # Verify payload for Bug 101
  payload_101 = reassigned_calls.first[:body]
  if payload_101[:assigned_to] != "kernel-security-sentinel@lists.suse.com" ||
     payload_101.dig(:comment, :body) != "Merged" ||
     payload_101.dig(:comment, :is_private) != true
    puts "  14g (reassign default payload) FAILED: Got #{payload_101.inspect}"
    test_14_passed = false
  end

  # Verify bugs 101 and 103 were deleted from tracker, but 102 remains
  remaining_ids = tracker.read_all.map { |b| b.bug_id.to_s }
  unless remaining_ids == ["102"]
    puts "  14h (tracker deleted reassigned bugs and preserved others) FAILED: Got #{remaining_ids.inspect}"
    test_14_passed = false
  end

  # 4. Test CLI option overrides
  # Seed bug 104 with all merged
  tracker.write_bug("104", {
    bug_id: "104",
    cve: "CVE-2026-0104",
    summary: "Override test bug",
    branches: { "SLE15-SP5": "Merged" }
  })

  reassigned_calls.clear
  test_cve.reassign({
    assignee: "custom-sentinel@suse.com",
    comment: "Custom merged note",
    yn_default: :yes
  })

  payload_104 = reassigned_calls.first[:body]
  if payload_104[:assigned_to] != "custom-sentinel@suse.com" ||
     payload_104.dig(:comment, :body) != "Custom merged note" ||
     payload_104.dig(:comment, :is_private) != true
    puts "  14i (CLI flag overrides for assignee and comment) FAILED: Got #{payload_104.inspect}"
    test_14_passed = false
  end

  # 5. Test REST error handling: throws BugzillaError and retains bug in tracker
  tracker.write_bug("105", {
    bug_id: "105",
    cve: "CVE-2026-0105",
    summary: "Error test bug",
    branches: { "SLE15-SP5": "Merged" }
  })

  test_cve.bugzilla_mock_proc = Proc.new do |path, params, method, body|
    raise KernelWork::BugzillaError.new("Bugzilla connection refused")
  end

  error_thrown = false
  begin
    test_cve.reassign({ yn_default: :yes })
  rescue KernelWork::BugzillaError => e
    error_thrown = true
  end

  unless error_thrown
    puts "  14j (reassign throws BugzillaError on REST failure) FAILED"
    test_14_passed = false
  end

  # Bug 105 MUST still exist in tracker
  bug_105_still_exists = false
  begin
    tracker.read_bug("105")
    bug_105_still_exists = true
  rescue KernelWork::BugNotFoundError
  end

  unless bug_105_still_exists
    puts "  14k (bug is preserved in tracker when Bugzilla update fails) FAILED"
    test_14_passed = false
  end

  if test_14_passed
    puts "Test Case 14 (kernel cve reassign) Passed"
  else
    failures += 1
  end
end


# --- Test Case 15: Default Incremental Fetch & --force ---
Dir.mktmpdir('cve-data-fetch-incremental') do |dir_path|
  orig_config = KernelWork.config.settings[:cve]
  KernelWork.config.settings[:cve] = {
    bugzilla_url: "https://apibugzilla.suse.com",
    bugzilla_user: "tester@suse.com",
    data_repo: dir_path,
    tracker_type: "local",
    bugzilla_min_query_delay: 0
  }

  tracker = KernelWork::CveTracker.create(KernelWork.config.cve.to_h)

  # 1. Seed tracker with a known bug and an orphaned bug
  tracker.write_bug("100", {
    bug_id: "100",
    cve: "CVE-2026-0100",
    summary: "Known bug 100",
    branches: { "SLE15-SP7": "Applied" }
  })
  tracker.write_bug("200", {
    bug_id: "200",
    cve: "CVE-2026-0200",
    summary: "Orphaned bug 200",
    branches: { "SLE15-SP7": "ToDo" }
  })

  test_cve = KernelWork::TestCve.new

  comment_calls = []
  test_cve.bugzilla_mock_proc = Proc.new do |path, params|
    if path == "bug"
      {
        "bugs" => [
          { "id" => 100, "status" => "CONFIRMED", "summary" => "CVE-2026-0100: kernel: known bug 100" },
          { "id" => 300, "status" => "CONFIRMED", "summary" => "CVE-2026-0300: kernel: new bug 300" }
        ]
      }
    elsif path =~ %r{bug/(\d+)/comment}
      bug_id = $1
      comment_calls << bug_id
      {
        "bugs" => {
          bug_id => {
            "comments" => [
              { "text" => "Security fix for CVE-2026-#{bug_id} bsc##{bug_id}\nSLE15-SP7: AUTO: backport 727e1f569855\n" }
            ]
          }
        }
      }
    end
  end

  test_15_passed = true

  # 2. Default fetch should only fetch comments for new bug 300, keep 100 as-is, and drop 200
  test_cve.fetch({})

  unless comment_calls == ["300"]
    puts "  15a (fetch only fetched comments for new bug 300, got: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # Check orphaned bug 200 was dropped
  bug_200_dropped = false
  begin
    tracker.read_bug("200")
  rescue KernelWork::BugNotFoundError
    bug_200_dropped = true
  end

  unless bug_200_dropped
    puts "  15b (orphaned bug 200 was not dropped) FAILED"
    test_15_passed = false
  end

  # Check known bug 100 kept its existing status 'Applied'
  bug_100 = tracker.read_bug("100")
  unless bug_100 && bug_100[:branches] && bug_100[:branches][:"SLE15-SP7"] == "Applied"
    puts "  15c (known bug 100 state was altered or lost, got: #{bug_100.inspect}) FAILED"
    test_15_passed = false
  end

  # Check new bug 300 was written to tracker
  bug_300 = tracker.read_bug("300")
  unless bug_300 && bug_300[:branches] && bug_300[:branches][:"SLE15-SP7"] == "ToDo"
    puts "  15d (new bug 300 was not saved properly, got: #{bug_300.inspect}) FAILED"
    test_15_passed = false
  end

  # 3. Second fetch with all bugs known should make zero comment calls
  comment_calls.clear
  test_cve.fetch({})

  unless comment_calls.empty?
    puts "  15e (second fetch made comment calls when all bugs known: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # 4. Fetch with --force should wipe and fetch all comments (both 100 and 300)
  comment_calls.clear
  test_cve.fetch({ force: true })

  unless comment_calls.sort == ["100", "300"]
    puts "  15f (force fetch did not fetch comments for all bugs, got: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # 5. Selective fetch with bug ID in bz_list should only wipe and re-fetch that bug
  bug_300 = tracker.read_bug("300")
  bug_300.set_status(:"SLE15-SP7", KernelWork::CVE::STATE_APPLIED)
  comment_calls.clear
  test_cve.fetch({ force: true, bz_list: ["100"] })

  unless comment_calls == ["100"]
    puts "  15g (selective fetch with bug ID re-fetched wrong bugs, got: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # Check that bug 300 retained its 'Applied' status
  bug_300_after = tracker.read_bug("300")
  unless bug_300_after && bug_300_after[:branches] && bug_300_after[:branches][:"SLE15-SP7"] == "Applied"
    puts "  15h (selective fetch wiped untargeted bug 300 state) FAILED"
    test_15_passed = false
  end

  # 6. Selective fetch with CVE ID
  comment_calls.clear
  test_cve.fetch({ force: true, bz_list: ["CVE-2026-300"] })

  unless comment_calls == ["300"]
    puts "  15i (selective fetch with CVE ID re-fetched wrong bugs, got: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # 7. Selective fetch with bsc# prefix
  comment_calls.clear
  test_cve.fetch({ force: true, bz_list: ["bsc#100"] })

  unless comment_calls == ["100"]
    puts "  15j (selective fetch with bsc# prefix re-fetched wrong bugs, got: #{comment_calls.inspect}) FAILED"
    test_15_passed = false
  end

  # 8. Selective fetch for uncached bug does not crash with BugNotFoundError
  comment_calls.clear
  begin
    test_cve.fetch({ force: true, bz_list: ["999"] })
  rescue KernelWork::BugNotFoundError => e
    puts "  15k (selective fetch for uncached bug raised BugNotFoundError: #{e.message}) FAILED"
    test_15_passed = false
  end

  # 9. Verify CLI OptionParser sets :bz_list and forces :force = true
  cli_opts = {}
  parser = OptionParser.new { |o| KernelWork::CLI::CVE::CveAction.set_opts(:fetch, o, cli_opts) }
  parser.parse!(["-b", "100", "--bz", "CVE-2026-0300"])
  unless cli_opts[:bz_list] == ["100", "CVE-2026-0300"] && cli_opts[:force] == true
    puts "  15l (OptionParser -b did not populate :bz_list or set :force, got: #{cli_opts.inspect}) FAILED"
    test_15_passed = false
  end

  if test_15_passed
    puts "Test Case 15 (Default Incremental Fetch, --force & Selective -b) Passed"
  else
    failures += 1
  end

  KernelWork.config.settings[:cve] = orig_config
end


# --- Test Case 16: kernel cve blacklist command ---
Dir.mktmpdir("test_cve_blacklist") do |tmpdir|
  test_16_passed = true

  # 1. Test option validation via CveAction.check_opts
  begin
    KernelWork::CLI::CVE::CveAction.check_opts({ action: :blacklist, bugzilla_id: "", bugzilla_ref: "bsc#12345#c1" })
    puts "  16a (check_opts missing bugzilla_id did not raise error) FAILED"
    test_16_passed = false
  rescue KernelWork::MissingArgumentError => e
    unless e.message.include?("bugzilla id")
      puts "  16a (unexpected error message: #{e.message}) FAILED"
      test_16_passed = false
    end
  end

  begin
    KernelWork::CLI::CVE::CveAction.check_opts({ action: :blacklist, bugzilla_id: "12345", bugzilla_ref: "" })
    puts "  16b (check_opts missing bugzilla_ref did not raise error) FAILED"
    test_16_passed = false
  rescue KernelWork::MissingArgumentError => e
    unless e.message.include?("bugzilla reference comment")
      puts "  16b (unexpected error message: #{e.message}) FAILED"
      test_16_passed = false
    end
  end

  # Setup temporary tracker
  test_cfg = {
    tracker_type: "local",
    data_repo: tmpdir
  }
  tracker = KernelWork::CveTracker.create(test_cfg)

  # Seed a bug in the tracker
  tracker.write_bug("12345", {
    bug_id: "12345",
    cve: "CVE-2026-99999",
    summary: "Vulnerability in network driver",
    branches: { "SLE15-SP7": "ToDo", "SLE15-SP6": "ToDo" }
  })

  # Mock Suse object to intercept runSystem and branch
  mock_suse = Object.new
  executed_commands = []
  mock_suse.define_singleton_method(:branch) { "SLE15-SP7" }
  mock_suse.define_singleton_method(:runSystem) do |cmd, raise_err = true|
    executed_commands << cmd
    true
  end
  mock_suse.define_singleton_method(:upstream) { nil }

  test_cve = KernelWork::TestCve.new
  test_cve.cve_tracker = tracker
  test_cve.kernel_source = mock_suse
  test_cve.instance_variable_set(:@branch, "SLE15-SP7")

  # 2. Blacklist using Bugzilla ID with bsc# prefix
  test_cve.blacklist({ bugzilla_id: "bsc#12345", bugzilla_ref: "bsc#12345#c1" })

  expected_cmd = "./scripts/cve_tools/blacklist-cve add CVE-2026-99999 SLE15-SP7 'bsc#12345#c1'"
  unless executed_commands.last == expected_cmd
    puts "  16c (expected command '#{expected_cmd}', got: '#{executed_commands.last}') FAILED"
    test_16_passed = false
  end

  bug_after_1 = tracker.read_bug("12345")
  unless bug_after_1 && bug_after_1[:branches] && bug_after_1[:branches][:"SLE15-SP7"] == "Blacklisted"
    puts "  16d (status was not set to Blacklisted for SLE15-SP7: #{bug_after_1.inspect}) FAILED"
    test_16_passed = false
  end

  # SLE15-SP6 should remain unchanged as ToDo
  unless bug_after_1[:branches][:"SLE15-SP6"] == "ToDo"
    puts "  16e (other branch status was modified unexpectedly: #{bug_after_1.inspect}) FAILED"
    test_16_passed = false
  end

  # 3. Blacklist using CVE ID directly for another branch
  mock_suse.define_singleton_method(:branch) { "SLE15-SP6" }
  test_cve.instance_variable_set(:@branch, "SLE15-SP6")

  test_cve.blacklist({ bugzilla_id: "CVE-2026-99999", bugzilla_ref: "https://bugzilla.suse.com/show_bug.cgi?id=12345#c2" })

  expected_cmd_2 = "./scripts/cve_tools/blacklist-cve add CVE-2026-99999 SLE15-SP6 'https://bugzilla.suse.com/show_bug.cgi?id=12345#c2'"
  unless executed_commands.last == expected_cmd_2
    puts "  16f (expected command '#{expected_cmd_2}', got: '#{executed_commands.last}') FAILED"
    test_16_passed = false
  end

  bug_after_2 = tracker.read_bug("12345")
  unless bug_after_2 && bug_after_2[:branches] && bug_after_2[:branches][:"SLE15-SP6"] == "Blacklisted"
    puts "  16g (status was not set to Blacklisted for SLE15-SP6: #{bug_after_2.inspect}) FAILED"
    test_16_passed = false
  end

  # 4. Error handling: non-existent bug
  begin
    test_cve.blacklist({ bugzilla_id: "99999", bugzilla_ref: "some_ref" })
    puts "  16h (non-existent bugzilla id did not raise BugNotFoundError) FAILED"
    test_16_passed = false
  rescue KernelWork::BugNotFoundError
    # Expected
  rescue => e
    puts "  16h (unexpected error type: #{e.class}) FAILED"
    test_16_passed = false
  end

  begin
    test_cve.blacklist({ bugzilla_id: "CVE-2026-00000", bugzilla_ref: "some_ref" })
    puts "  16i (non-existent CVE id did not raise BugNotFoundError) FAILED"
    test_16_passed = false
  rescue KernelWork::BugNotFoundError
    # Expected
  rescue => e
    puts "  16i (unexpected error type: #{e.class}) FAILED"
    test_16_passed = false
  end

  if test_16_passed
    puts "Test Case 16 (kernel cve blacklist) Passed"
  else
    failures += 1
  end
end


# --- Test Case 17: Distro Column Header Coloring in status view ---
begin
  test_17_passed = true
  test_cve_inst = KernelWork::TestCve.new

  # 1. Unit test distro_column_state precedence
  # Create sample CVE fixtures
  cve_todo = KernelWork::CVE.new(branches: { "D1" => KernelWork::CVE::STATE_TODO })
  cve_applied = KernelWork::CVE.new(branches: { "D1" => KernelWork::CVE::STATE_APPLIED, "D2" => KernelWork::CVE::STATE_APPLIED })
  cve_pushed = KernelWork::CVE.new(branches: { "D1" => KernelWork::CVE::STATE_PUSHED, "D2" => KernelWork::CVE::STATE_PUSHED, "D3" => KernelWork::CVE::STATE_PUSHED })
  cve_merged = KernelWork::CVE.new(branches: { "D1" => KernelWork::CVE::STATE_MERGED, "D2" => KernelWork::CVE::STATE_MERGED, "D3" => KernelWork::CVE::STATE_MERGED, "D4" => KernelWork::CVE::STATE_MERGED, "D5" => KernelWork::CVE::STATE_MERGED })
  cve_blacklisted = KernelWork::CVE.new(branches: { "D5" => KernelWork::CVE::STATE_BLACKLISTED, "D6" => KernelWork::CVE::STATE_BLACKLISTED })

  # D1: has ToDo, Applied, Pushed, Merged => should be STATE_TODO
  d1_state = test_cve_inst.send(:distro_column_state, "D1", [cve_todo, cve_applied, cve_pushed, cve_merged])
  if d1_state != KernelWork::CVE::STATE_TODO
    puts "  17a (distro with ToDo returns STATE_TODO) FAILED: Got #{d1_state}"
    test_17_passed = false
  end

  # D2: has Applied, Pushed, Merged => should be STATE_APPLIED
  d2_state = test_cve_inst.send(:distro_column_state, "D2", [cve_applied, cve_pushed, cve_merged])
  if d2_state != KernelWork::CVE::STATE_APPLIED
    puts "  17b (distro with Applied returns STATE_APPLIED) FAILED: Got #{d2_state}"
    test_17_passed = false
  end

  # D3: has Pushed, Merged => should be STATE_PUSHED
  d3_state = test_cve_inst.send(:distro_column_state, "D3", [cve_pushed, cve_merged])
  if d3_state != KernelWork::CVE::STATE_PUSHED
    puts "  17c (distro with Pushed returns STATE_PUSHED) FAILED: Got #{d3_state}"
    test_17_passed = false
  end

  # D4: has only Merged => should be STATE_MERGED
  d4_state = test_cve_inst.send(:distro_column_state, "D4", [cve_merged])
  if d4_state != KernelWork::CVE::STATE_MERGED
    puts "  17d (distro with only Merged returns STATE_MERGED) FAILED: Got #{d4_state}"
    test_17_passed = false
  end

  # D5: has Merged and Blacklisted => should be STATE_MERGED
  d5_state = test_cve_inst.send(:distro_column_state, "D5", [cve_merged, cve_blacklisted])
  if d5_state != KernelWork::CVE::STATE_MERGED
    puts "  17e (distro with Merged + Blacklisted returns STATE_MERGED) FAILED: Got #{d5_state}"
    test_17_passed = false
  end

  # D6: has only Blacklisted => should be STATE_MERGED
  d6_state = test_cve_inst.send(:distro_column_state, "D6", [cve_blacklisted])
  if d6_state != KernelWork::CVE::STATE_MERGED
    puts "  17f (distro with only Blacklisted returns STATE_MERGED) FAILED: Got #{d6_state}"
    test_17_passed = false
  end

  # 2. Integration test: verify status CLI header output formatting
  Dir.mktmpdir("test_cve_header_color") do |dir_path|
    test_cfg = {
      tracker_type: "local",
      data_repo: dir_path
    }
    tracker = KernelWork::CveTracker.create(test_cfg)
    test_cve_inst.cve_tracker = tracker

    tracker.write_bug("1", {
      bug_id: "1",
      cve: "CVE-2026-0001",
      branches: { "BR-TODO" => "ToDo", "BR-APPL" => "Applied", "BR-PUSH" => "Pushed", "BR-MERG" => "Merged" }
    })
    tracker.write_bug("2", {
      bug_id: "2",
      cve: "CVE-2026-0002",
      branches: { "BR-APPL" => "Merged", "BR-PUSH" => "Merged", "BR-MERG" => "Blacklisted" }
    })

    orig_stdout = $stdout
    output = ""
    begin
      $stdout = StringIO.new
      test_cve_inst.status({})
      output = $stdout.string
    ensure
      $stdout = orig_stdout
    end

    header_line = output.split("\n").first || ""
    expected_todo_col = KernelWork::CVE.colour(KernelWork::CVE::STATE_TODO, "BR-TODO")
    expected_appl_col = KernelWork::CVE.colour(KernelWork::CVE::STATE_APPLIED, "BR-APPL")
    expected_push_col = KernelWork::CVE.colour(KernelWork::CVE::STATE_PUSHED, "BR-PUSH")
    expected_merg_col = KernelWork::CVE.colour(KernelWork::CVE::STATE_MERGED, "BR-MERG")

    unless header_line.include?(expected_todo_col)
      puts "  17g (header output contains red BR-TODO) FAILED: Got header #{header_line.inspect}"
      test_17_passed = false
    end
    unless header_line.include?(expected_appl_col)
      puts "  17h (header output contains brown BR-APPL) FAILED: Got header #{header_line.inspect}"
      test_17_passed = false
    end
    unless header_line.include?(expected_push_col)
      puts "  17i (header output contains blue BR-PUSH) FAILED: Got header #{header_line.inspect}"
      test_17_passed = false
    end
    unless header_line.include?(expected_merg_col)
      puts "  17j (header output contains green BR-MERG) FAILED: Got header #{header_line.inspect}"
      test_17_passed = false
    end
    unless header_line.include?("CVE BugID (2)")
      puts "  17k (header output contains CVE BugID (2)) FAILED: Got header #{header_line.inspect}"
      test_17_passed = false
    end
  end

  if test_17_passed
    puts "Test Case 17 (Distro Column Header Coloring) Passed"
  else
    failures += 1
  end
end


# --- Test Case 18: CveCoordinator status logging and refresh ---
Dir.mktmpdir("test_cve_coordinator_logging") do |tmpdir|
  test_18_passed = true

  tracker = KernelWork::CveTracker.create({ tracker_type: "local", data_repo: tmpdir })
  tracker.write_bug("55555", {
    bug_id: "55555",
    cve: "CVE-2026-55555",
    summary: "Test bug for coordinator",
    fix_sha: "abcd1111",
    branches: { "SLE15-SP7": KernelWork::CVE::STATE_TODO }
  })

  logged_messages = []
  coordinator = KernelWork::CveCoordinator.new(tracker: tracker)
  coordinator.define_singleton_method(:log) do |lvl, msg|
    logged_messages << { level: lvl, msg: msg }
  end

  # 1. Test set_status logs INFO message
  cve_obj = tracker.read_bug("55555")
  coordinator.set_status(cve_obj, "SLE15-SP7", KernelWork::CVE::STATE_APPLIED)

  expected_applied_colored = KernelWork::CVE.colour(KernelWork::CVE::STATE_APPLIED)
  expected_log = "Successfully updated status of Bug #55555 to '#{expected_applied_colored}'."

  unless logged_messages.any? { |l| l[:level] == :INFO && l[:msg] == expected_log }
    puts "  18a (set_status did not log INFO status update message) FAILED: Got #{logged_messages.inspect}"
    test_18_passed = false
  end

  # Check in-memory CVE was updated
  if cve_obj.get_status("SLE15-SP7") != KernelWork::CVE::STATE_APPLIED
    puts "  18b (in-memory CVE branch status was not updated) FAILED"
    test_18_passed = false
  end

  # 2. Test refresh logs status changes but does not log when unchanged
  mock_ks = Object.new
  mock_ks.define_singleton_method(:branch) { "SLE15-SP7" }
  mock_ks.define_singleton_method(:unpushed_commits_cmd) { "log-unpushed" }
  mock_ks.define_singleton_method(:unmerged_commits_cmd) { "log-unmerged" }
  mock_ks.define_singleton_method(:runGit) do |cmd|
    case cmd
    when "log-unpushed" then ""
    when "log-unmerged" then "suse_sha_merged\n"
    else ""
    end
  end
  mock_ks.define_singleton_method(:get_suse_commit) do |sha|
    sha == "abcd1111" ? "suse_sha_merged" : nil
  end

  coordinator.kernel_source = mock_ks

  # cve status is currently APPLIED; calculate_state will return PUSHED (in unmerged_commits)
  logged_messages.clear
  coordinator.refresh("SLE15-SP7")

  expected_pushed_colored = KernelWork::CVE.colour(KernelWork::CVE::STATE_PUSHED)
  expected_refresh_log = "Successfully updated status of Bug #55555 to '#{expected_pushed_colored}'."

  unless logged_messages.any? { |l| l[:level] == :INFO && l[:msg] == expected_refresh_log }
    puts "  18c (refresh did not log INFO status update on state transition) FAILED: Got #{logged_messages.inspect}"
    test_18_passed = false
  end

  # Refresh again without state changes: should not log status update
  logged_messages.clear
  coordinator.refresh("SLE15-SP7")

  if logged_messages.any? { |l| l[:msg].include?("Successfully updated status of Bug #55555") }
    puts "  18d (refresh logged status update when state was unchanged) FAILED: Got #{logged_messages.inspect}"
    test_18_passed = false
  end

  if test_18_passed
    puts "Test Case 18 (CveCoordinator Status Logging and Refresh) Passed"
  else
    failures += 1
  end
end


# --- Test Output ---
if failures == 0
  puts "All CVE tests passed successfully!"
  exit 0
else
  puts "#{failures} CVE test(s) failed."
  exit 1
end
