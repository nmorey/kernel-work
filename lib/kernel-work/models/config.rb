require 'yaml'
require 'fileutils'

module KernelWork
  # Configuration management for Kernel Work
  class Config
    class << self
      attr_accessor :custom_config_path
      attr_accessor :force_generation
    end

    # Default configuration values
    DEFAULTS = {
      linux_git_env_var: "LINUX_GIT",
      kernel_source_dir_env_var: "KERNEL_SOURCE_DIR",
      hyperlinks: true,
      difftool: "meld",
      linux: {
        build_opts: {
          arch: :x86_64,
          j: "$(nproc --all --ignore=4)",
          cc: nil,
          hostcc: nil,
          verbose: false,
          old_kernel: false,
          full: false,
          build: false,
          build_subset: []
        },
        default_j_opt: "$(nproc --all --ignore=4)",
        remote: "SUSE",
        git_fixes_url: "http://fixes.prg2.suse.org/current/",
        git_fixes_subtree: "infiniband",
        maintainer_branches: [ "linux-rdma/for-rc", "linux-rdma/for-next" ],
        # Default compiler rules
        compiler_rules: [
          { :range => "0.0...4.0", :gcc => "gcc-4.8", :cflags => "" },
          { :range => "4.0..5.3",  :gcc => "gcc-7",   :cflags => ""   },
          {                        :gcc => "gcc",     :cflags => " -std=gnu11" }
        ],
        # Default archs
        # Note: Arch keys are strings in usage, but symbols in this hash definition.
        # We will ensure they are accessible as needed.
        archs: {
            :x86_64 => {
                :CC => "CC=\"ccache gcc\"",
            },
            :arm64 => {
                :CC => "CC=\"ccache gcc\"",
                :CROSS_COMPILE => "aarch64-suse-linux-",
                :ARCH => "ARCH=arm64",
            },
            :s390x => {
                :CC => "CC=\"ccache gcc\"",
                :CROSS_COMPILE => "s390x-suse-linux-",
                :ARCH => "ARCH=s390",
            }
        }
      },
      kernel_source: {
        remote: "origin",
        # Default branches
        branches: [
            {  :name => "SLE15-SP6-LTSS",
               :ref => "git-fixes",
            },
            {  :name => "SLE15-SP7",
               :ref => "git-fixes",
            },
            {  :name => "SL-16.0",
               :ref => "git-fixes",
            },
            {  :name => "SL-16.1",
               :ref => "git-fixes",
            },
            {  :name => "cve/linux-5.14-LTSS",
               :ref => "git-fixes"
            },
            {  :name => "cve/linux-5.3-LTSS",
               :ref => "git-fixes"
            },
            {  :name => "SLE11-SP4-LTSS",
               :ref => "git-fixes",
               :no_sorted_series => true
            },
        ]
      },
      cve: {
        bugzilla_url: "https://apibugzilla.suse.com",
        bugzilla_user: "",
        bugzilla_min_query_delay: 0.5,
        data_repo: "~/workspace/cve-data",
        tracker_type: "local",
        tracker_url: "",
        reassign_to: "kernel-security-sentinel@lists.suse.com",
        reassign_comment: "Merged"
      },
      test: {
        default_target: nil,
        defaults: {},
        targets: {}
      }
    }

    # Initialize a new Config object with defaults and load from file
    def initialize
      @settings = deep_copy(DEFAULTS)
      load_config
      if self.class.force_generation
        save_config
      end
    end

    # Access the raw settings hash
    # @return [Hash]
    def settings
        @settings
    end

    # Get the environment variable name for LINUX_GIT
    # @return [String]
    def linux_git_env_var
        @settings[:linux_git_env_var]
    end

    # Get the environment variable name for KERNEL_SOURCE_DIR
    # @return [String]
    def kernel_source_dir_env_var
        @settings[:kernel_source_dir_env_var]
    end

    # Get the default hyperlinks configuration
    # @return [Boolean]
    def hyperlinks
        @settings[:hyperlinks].nil? ? true : @settings[:hyperlinks]
    end

    attr_writer :linux_git, :kernel_source_dir, :difftool

    # Get the command used to compare patches, from CLI override or config
    # @return [String]
    def difftool
        @difftool || @settings[:difftool] || DEFAULTS[:difftool]
    end

    # Get the path to LINUX_GIT from environment or override
    # @return [String, nil]
    def linux_git
        @linux_git || (ENV[linux_git_env_var].chomp if ENV[linux_git_env_var])
    end

    # Get the path to KERNEL_SOURCE_DIR from environment or override
    # @return [String, nil]
    def kernel_source_dir
        @kernel_source_dir || (ENV[kernel_source_dir_env_var].chomp if ENV[kernel_source_dir_env_var])
    end

    # Access Linux specific configuration
    # @return [RecursiveConfig]
    def linux
        RecursiveConfig.new(@settings[:linux])
    end

    # Access kernel-source specific configuration
    # @return [RecursiveConfig]
    def kernel_source
        RecursiveConfig.new(@settings[:kernel_source])
    end

    # Access CVE specific configuration
    # @return [RecursiveConfig]
    def cve
        RecursiveConfig.new(@settings[:cve] || {})
    end

    # Access test target and deployment configuration
    # @return [RecursiveConfig]
    def test
        RecursiveConfig.new(@settings[:test] || {})
    end

    # Access global test target defaults
    # @return [Hash]
    def test_defaults
        @settings.dig(:test, :defaults) || {}
    end

    # Find test target by explicit target name or by matching active branch
    # @param target_name [String, Symbol, nil] Explicit target name, or nil for branch lookup
    # @param branch [String, nil] Current working branch name
    # @return [TargetOpts, nil] Found target configuration as a TargetOpts, or nil
    def find_test_target(target_name = nil, branch = nil)
        targets = @settings.dig(:test, :targets) || {}
        defaults = test_defaults

        if target_name
            t_key = targets.keys.find { |k| k.to_s == target_name.to_s }
            return nil unless t_key
            return TargetOpts.from_config(t_key.to_s, targets[t_key], defaults: defaults)
        end

        if branch
            t_key = targets.keys.find do |k|
                targets[k][:branch].to_s == branch.to_s
            end
            if t_key
                return TargetOpts.from_config(t_key.to_s, targets[t_key], defaults: defaults)
            end
        end

        def_name = @settings.dig(:test, :default_target)
        if def_name
            t_key = targets.keys.find { |k| k.to_s == def_name.to_s }
            if t_key
                return TargetOpts.from_config(t_key.to_s, targets[t_key], defaults: defaults)
            end
        end

        nil
    end

    # Load configuration from YAML file and merge with defaults
    def load_config
        file = config_file
        if File.exist?(file)
            loaded = YAML.load_file(file, symbolize_names: true) || {}
            if loaded.key?(:upstream) || loaded.key?("upstream")
                raise DeprecatedConfigError.new(:upstream, :linux)
            end
            if loaded.key?(:suse) || loaded.key?("suse")
                raise DeprecatedConfigError.new(:suse, :kernel_source)
            end
            deep_merge!(@settings, loaded)
            sync_build_opts!(loaded)
        else
            save_config # Save defaults if no config exists
        end
    end

    # Save current configuration to YAML file
    def save_config
        file = config_file
        dir = File.dirname(file)
        FileUtils.mkdir_p(dir) unless File.directory?(dir)
        File.write(file, @settings.to_yaml)
    end

    # Get the path to the configuration file
    # @return [String]
    def config_file
        return self.class.custom_config_path if self.class.custom_config_path
        config_home = ENV['XDG_CONFIG_HOME']
        if config_home.nil? || config_home.empty?
            config_home = File.join(Dir.home, '.config')
        end
        File.join(config_home, 'kernel-work', 'config.yml')
    end

    private

    # Deep copy a hash
    # @param hash [Hash]
    # @return [Hash]
    def deep_copy(hash)
      Marshal.load(Marshal.dump(hash))
    end

    # Deep merge source hash into target hash
    # @param target [Hash]
    # @param source [Hash]
    # @return [Hash]
    def deep_merge!(target, source)
      source.each do |key, value|
        if target[key].is_a?(Hash) && value.is_a?(Hash)
          deep_merge!(target[key], value)
        else
          target[key] = value
        end
      end
      target
    end

    # Synchronize build options and default_j_opt between config and defaults
    # @param loaded [Hash]
    def sync_build_opts!(loaded = {})
      return unless @settings[:linux].is_a?(Hash)

      @settings[:linux][:build_opts] ||= deep_copy(DEFAULTS[:linux][:build_opts])

      loaded_linux = loaded[:linux] || loaded["linux"] || {}

      # Handle top-level build_opts
      top_build_opts = loaded[:build_opts] || loaded["build_opts"]
      if top_build_opts.is_a?(Hash)
        top_build_opts.each do |k, v|
          @settings[:linux][:build_opts][k.to_sym] = v
        end
      end

      # Handle build_opts under linux with string or symbol keys
      if loaded_linux.is_a?(Hash)
        linux_build_opts = loaded_linux[:build_opts] || loaded_linux["build_opts"]
        if linux_build_opts.is_a?(Hash)
          linux_build_opts.each do |k, v|
            @settings[:linux][:build_opts][k.to_sym] = v
          end
        end

        # Direct linux: build: true
        val = loaded_linux[:build].nil? ? loaded_linux["build"] : loaded_linux[:build]
        @settings[:linux][:build_opts][:build] = val unless val.nil?

        default_j = loaded_linux[:default_j_opt] || loaded_linux["default_j_opt"]
        if default_j && (!linux_build_opts || (!linux_build_opts[:j] && !linux_build_opts["j"]))
          @settings[:linux][:build_opts][:j] = default_j
        elsif linux_build_opts && (linux_build_opts[:j] || linux_build_opts["j"])
          @settings[:linux][:default_j_opt] = (linux_build_opts[:j] || linux_build_opts["j"])
        end
      end

      # Direct top-level build: true
      top_build = loaded[:build].nil? ? loaded["build"] : loaded[:build]
      @settings[:linux][:build_opts][:build] = top_build unless top_build.nil?
    end

    # Wrapper class for recursive configuration access via method calls or brackets
    class RecursiveConfig
        # Initialize with a hash or array
        # @param obj [Hash, Array]
        def initialize(obj)
            @obj = obj
        end

        # Access value by key
        # @param key [Symbol, String]
        # @return [Object, RecursiveConfig]
        def []=(key, val)
            @obj[key] = val
        end

        # Access value by key
        # @param key [Symbol, String]
        # @return [Object, RecursiveConfig]
        def [](key)
            val = get_value(key)
            wrap(val)
        end

        # Handle dynamic method calls for configuration keys
        def method_missing(name, *args, &block)
            if @obj.is_a?(Hash)
                val = get_value(name)
                # If val is nil, try string version of name
                if val.nil? && !@obj.key?(name)
                     val = get_value(name.to_s)
                end

                # If we found something, wrap it
                if !val.nil? || @obj.key?(name) || @obj.key?(name.to_s)
                     return wrap(val)
                end
            end

            if @obj.respond_to?(name)
                return @obj.public_send(name, *args, &block)
            end

            super
        end

        # Convert to raw hash
        # @return [Hash]
        def to_h
            @obj
        end

        # Convert to raw array
        # @return [Array]
        def to_a
            return @obj if @obj.is_a?(Array)
            super
        end

        # Check if it responds to a method
        def respond_to_missing?(name, include_private = false)
            @obj.respond_to?(name, include_private) || super
        end

        private

        # Get value from the underlying object
        def get_value(key)
             @obj[key]
        end

        # Wrap value in RecursiveConfig if it's a hash or array containing hashes
        def wrap(val)
            if val.is_a?(Hash)
                RecursiveConfig.new(val)
            elsif val.is_a?(Array)
                val.map { |v| wrap(v) }
            else
                val
            end
        end
    end
  end

  # Get the global configuration instance
  # @return [Config]
  def self.config
    @config ||= Config.new
  end

  # Configure KernelWork
  # @yield [config]
  def self.configure
    yield config
  end
end
