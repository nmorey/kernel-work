# frozen_string_literal: true

module KernelWork
    # Coordinates active repository environments, on-demand branch validation,
    # and collaborator model lifecycles for Kernel Work operations.
    class Toolbox < Common
        # @!attribute [w] linux
        attr_writer :linux
        # @!attribute [w] kernel_source
        attr_writer :kernel_source
        # @!attribute [w] workflow
        attr_writer :workflow
        # @!attribute [w] kernel_deployer
        attr_writer :kernel_deployer
        # @!attribute [w] commit_resolver
        attr_writer :commit_resolver
        # @!attribute [w] cve_tracker
        attr_writer :cve_tracker
        # @!attribute [w] bugzilla
        attr_writer :bugzilla
        # @!attribute [w] cve_coordinator
        attr_writer :cve_coordinator
        # @!attribute [w] lore_series_resolver
        attr_writer :lore_series_resolver

        # @!attribute [r] linux_path
        #   @return [String, nil]
        attr_reader :linux_path
        # @!attribute [r] kernel_source_path
        #   @return [String, nil]
        attr_reader :kernel_source_path

        # Initialize a new Toolbox instance
        # @param linux_path [String, nil] Path to upstream Linux git repository
        # @param kernel_source_path [String, nil] Path to SUSE kernel-source repository
        # @param linux [Linux, nil] Pre-configured Linux instance
        # @param kernel_source [KernelSource, nil] Pre-configured KernelSource instance
        # @param workflow [Workflow, nil] Pre-configured Workflow instance
        # @param kernel_deployer [KernelDeployer, nil] Pre-configured KernelDeployer instance
        # @param commit_resolver [CommitResolver, nil] Pre-configured CommitResolver instance
        # @param cve_tracker [CveTracker, nil] Pre-configured CveTracker instance
        # @param bugzilla [BugzillaClient, nil] Pre-configured BugzillaClient instance
        def initialize(linux_path: nil,
                       kernel_source_path: nil,
                       linux: nil,
                       kernel_source: nil,
                       workflow: nil,
                       kernel_deployer: nil,
                       commit_resolver: nil,
                       cve_tracker: nil,
                       bugzilla: nil)
            @linux_path = linux_path
            @kernel_source_path = kernel_source_path
            @linux = linux
            @kernel_source = kernel_source
            @workflow = workflow
            @kernel_deployer = kernel_deployer
            @commit_resolver = commit_resolver
            @cve_tracker = cve_tracker
            @bugzilla = bugzilla
        end

        # Access the Linux domain model lazily
        # @return [Linux]
        def linux
            @linux ||= Linux.new(@linux_path)
        end

        # Access the KernelSource domain model lazily
        # @return [KernelSource]
        def kernel_source
            @kernel_source ||= KernelSource.new(@kernel_source_path)
        end

        # Access the Workflow orchestration service lazily
        # @return [Workflow]
        def workflow
            @workflow ||= Workflow.new(linux: linux, kernel_source: kernel_source, lore_series_resolver: lore_series_resolver)
        end

        # Access the LoreSeriesResolver domain model lazily
        # @return [LoreSeriesResolver]
        def lore_series_resolver
            @lore_series_resolver ||= LoreSeriesResolver.new(linux: linux)
        end

        # Access the KernelDeployer domain model lazily
        # @return [KernelDeployer]
        def kernel_deployer
            @kernel_deployer ||= KernelDeployer.new(linux)
        end

        # Access the CommitResolver domain model lazily
        # @return [CommitResolver]
        def commit_resolver
            @commit_resolver ||= CommitResolver.new(
                linux: linux,
                tracker: cve_tracker,
                series_resolver: lore_series_resolver
            )
        end

        # Access the CVE tracker domain model lazily
        # @return [CveTracker]
        def cve_tracker
            @cve_tracker ||= CveTracker.create(KernelWork.config.cve.to_h, self)
        end

        # Access the Bugzilla client lazily
        # @return [BugzillaClient]
        def bugzilla
            @bugzilla ||= BugzillaClient.new(KernelWork.config.cve.to_h)
        end

        # Access the CVE coordinator lazily
        # @return [CveCoordinator]
        def cve_coordinator
            @cve_coordinator ||= CveCoordinator.new(tracker: cve_tracker, bugzilla: bugzilla, kernel_source: kernel_source)
        end

        # Verify on demand that the Linux repository is on a recognized branch
        # @return [String] Current verified Linux branch name
        # @raise [UnknownBranch] If repository is on an unconfigured or detached branch
        def verify_linux_branch!
            linux.branch
        end

        # Verify on demand that the KernelSource repository is on a recognized branch
        # @return [String] Current verified KernelSource branch name
        # @raise [UnknownBranch] If repository is on an unconfigured branch
        def verify_kernel_source_branch!
            kernel_source.branch
        end

        # Verify on demand that both Linux and KernelSource repositories are on recognized branches
        # @return [Array<String>] Verified [linux_branch, kernel_source_branch]
        def verify_branches!
            [verify_linux_branch!, verify_kernel_source_branch!]
        end
    end
end
