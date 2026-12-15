# frozen_string_literal: true

module KernelWork
    module CLI
        # Shared model access mixin module for CLI controllers and action handlers.
        #
        # Delegates to a centralized {Toolbox} coordinator instance, providing
        # backward-compatible individual accessors while allowing test injection
        # of the entire environment through a single seam (#toolbox=).
        module ModelAccess
            # Set the Toolbox coordinator instance
            # @param value [Toolbox] Toolbox instance
            # @return [Toolbox]
            attr_writer :toolbox

            # Access the Toolbox coordinator lazily
            # @return [Toolbox]
            def toolbox
                @toolbox ||= Toolbox.new
            end

            # Set the Linux domain model instance
            # @param val [Linux] Linux instance
            def linux=(val)
                toolbox.linux = val
            end

            # Set the KernelSource domain model instance
            # @param val [KernelSource] KernelSource instance
            def kernel_source=(val)
                toolbox.kernel_source = val
            end

            # Set the Workflow orchestrator instance
            # @param val [Workflow] Workflow instance
            def workflow=(val)
                toolbox.workflow = val
            end

            # Set the KernelDeployer domain model instance
            # @param val [KernelDeployer] KernelDeployer instance
            def kernel_deployer=(val)
                toolbox.kernel_deployer = val
            end

            # Set the CommitResolver domain model instance
            # @param val [CommitResolver] CommitResolver instance
            def commit_resolver=(val)
                toolbox.commit_resolver = val
            end

            # Set the CVE tracker domain model instance
            # @param val [CveTracker] CveTracker instance
            def cve_tracker=(val)
                toolbox.cve_tracker = val
            end

            # Set the Bugzilla client instance
            # @param val [BugzillaClient] BugzillaClient instance
            def bugzilla=(val)
                toolbox.bugzilla = val
            end

            # Set the CveCoordinator domain model instance
            # @param val [CveCoordinator] CveCoordinator instance
            def cve_coordinator=(val)
                toolbox.cve_coordinator = val
            end

            # Set the LoreSeriesResolver domain model instance
            # @param val [LoreSeriesResolver] LoreSeriesResolver instance
            def lore_series_resolver=(val)
                toolbox.lore_series_resolver = val
            end

            # Access the Linux domain model lazily
            # @return [Linux]
            def linux
                toolbox.linux
            end

            # Access the KernelSource domain model lazily
            # @return [KernelSource]
            def kernel_source
                toolbox.kernel_source
            end

            # Access the Workflow orchestration service lazily
            # @return [Workflow]
            def workflow
                toolbox.workflow
            end

            # Access the KernelDeployer domain model lazily
            # @return [KernelDeployer]
            def kernel_deployer
                toolbox.kernel_deployer
            end

            # Access the CommitResolver domain model lazily
            # @return [CommitResolver]
            def commit_resolver
                toolbox.commit_resolver
            end

            # Access the CVE tracker domain model lazily
            # @return [CveTracker]
            def cve_tracker
                toolbox.cve_tracker
            end

            # Access the Bugzilla client lazily
            # @return [BugzillaClient]
            def bugzilla
                toolbox.bugzilla
            end

            # Access the CVE coordinator lazily
            # @return [CveCoordinator]
            def cve_coordinator
                toolbox.cve_coordinator
            end

            # Access the LoreSeriesResolver domain model lazily
            # @return [LoreSeriesResolver]
            def lore_series_resolver
                toolbox.lore_series_resolver
            end
        end
    end
end
