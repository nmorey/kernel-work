module KernelWork
    # Encapsulates build configuration options for kernel compilation operations
    class LinuxBuildOpts
        # @!attribute [rw] arch
        #   @return [Symbol] Target build architecture
        attr_accessor :arch

        # @!attribute [rw] j
        #   @return [Integer, nil] Parallel build jobs count
        attr_accessor :j

        # @!attribute [rw] cc
        #   @return [String, nil] Compiler override
        attr_accessor :cc

        # @!attribute [rw] hostcc
        #   @return [String, nil] Host compiler override
        attr_accessor :hostcc

        # @!attribute [rw] verbose
        #   @return [Boolean] Enable verbose build output (V=1)
        attr_accessor :verbose

        # @!attribute [rw] old_kernel
        #   @return [Boolean] Enable M= build flag for older kernels
        attr_accessor :old_kernel

        # @!attribute [rw] full
        #   @return [Boolean] If true, do not disable MODVERSIONS and debug symbols in oldconfig
        attr_accessor :full

        # @!attribute [rw] build
        #   @return [Boolean] Whether to execute build after applying commits
        attr_accessor :build

        # @!attribute [rw] build_subset
        #   @return [Array<String>] Subtree path list to restrict the build to
        attr_accessor :build_subset

        # Initialize build options from passed arguments, global configuration, or defaults
        # @param arch [Symbol, String, nil] Target build architecture
        # @param j [Integer, String, nil] Parallel build jobs count
        # @param cc [String, nil] Compiler override
        # @param hostcc [String, nil] Host compiler override
        # @param verbose [Boolean, nil] Enable verbose build output
        # @param old_kernel [Boolean, nil] Enable M= build option for older kernels
        # @param full [Boolean, nil] Keep MODVERSIONS and debug info
        # @param build [Boolean, nil] Execute build after applying
        # @param build_subset [Array<String>, String, nil] Target subtree paths
        def initialize(arch: nil, j: nil, cc: nil, hostcc: nil, verbose: nil, old_kernel: nil, full: nil, build: nil, build_subset: nil)
            defaults = Config::DEFAULTS.dig(:linux, :build_opts) || {}
            cfg = begin
                KernelWork.config.linux.build_opts
            rescue StandardError
                nil
            end

            cfg_arch = (cfg ? (cfg.arch rescue nil) : nil)
            resolved_arch = arch.nil? ? (cfg_arch || defaults[:arch]) : arch
            @arch = resolved_arch.to_s.to_sym

            cfg_j = (cfg ? (cfg.j rescue nil) : nil)
            cfg_j ||= (KernelWork.config.linux.default_j_opt rescue nil)
            @j = j.nil? ? (cfg_j || defaults[:j]) : j

            cfg_cc = (cfg ? (cfg.cc rescue nil) : nil)
            @cc = cc.nil? ? (cfg_cc.nil? ? defaults[:cc] : cfg_cc) : cc

            cfg_hostcc = (cfg ? (cfg.hostcc rescue nil) : nil)
            @hostcc = hostcc.nil? ? (cfg_hostcc.nil? ? defaults[:hostcc] : cfg_hostcc) : hostcc

            cfg_verbose = (cfg ? (cfg.verbose rescue nil) : nil)
            resolved_verbose = verbose.nil? ? (cfg_verbose.nil? ? defaults[:verbose] : cfg_verbose) : verbose
            @verbose = !!resolved_verbose

            cfg_old_kernel = (cfg ? (cfg.old_kernel rescue nil) : nil)
            resolved_old_kernel = old_kernel.nil? ? (cfg_old_kernel.nil? ? defaults[:old_kernel] : cfg_old_kernel) : old_kernel
            @old_kernel = !!resolved_old_kernel

            cfg_full = (cfg ? (cfg.full rescue nil) : nil)
            resolved_full = full.nil? ? (cfg_full.nil? ? defaults[:full] : cfg_full) : full
            @full = !!resolved_full

            cfg_build = (cfg ? (cfg.build rescue nil) : nil)
            resolved_build = build.nil? ? (cfg_build.nil? ? defaults[:build] : cfg_build) : build
            @build = !!resolved_build

            cfg_subset = (cfg ? (cfg.build_subset rescue nil) : nil)
            resolved_subset = build_subset.nil? ? (cfg_subset || defaults[:build_subset]) : build_subset
            @build_subset = Array(resolved_subset).map(&:to_s)
        end

        # Convert all build options to a Hash
        # @return [Hash{Symbol => Object}] Hash representation of all build options
        def to_h
            {
                arch: @arch,
                j: @j,
                cc: @cc,
                hostcc: @hostcc,
                verbose: @verbose,
                old_kernel: @old_kernel,
                full: @full,
                build: @build,
                build_subset: @build_subset
            }
        end
    end
end
