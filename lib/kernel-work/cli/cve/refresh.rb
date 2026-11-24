# frozen_string_literal: true

module KernelWork
    # Command-line interface controllers and action handlers
    module CLI
        # Module exposing CVE commands nested under 'cve'
        module CVE
            class CveAction
                # Refresh CVE status for the current branch.
                # @param _opts [Hash] Options hash.
                # @return [void]
                def refresh(_opts)
                    initialize_repo
                    cve_coordinator.refresh(branch)
                end
            end
        end
    end
end
