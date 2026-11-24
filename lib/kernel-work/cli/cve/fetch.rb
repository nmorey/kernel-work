# frozen_string_literal: true

module KernelWork
    # Command-line interface controllers and action handlers
    module CLI
        # Module exposing CVE commands nested under 'cve'
        module CVE
            class CveAction
                # Fetch CVE bugs assigned to the user from Bugzilla.
                #
                # Reassigned and resolved bugs are pruned from local cache.
                # By default, details (comments) are fetched only for new/unknown CVE bugs,
                # keeping known cached CVEs as-is. Passing opts[:force] forces a complete
                # refresh and re-fetches details for all CVEs. Passing opts[:bz_list] selectively
                # clears and re-fetches details only for the specified bugs or CVE IDs.
                #
                # @param opts [Hash] Options hash (:bugzilla_user, :force, :bz_list)
                # @return [Integer] Command exit status code
                # @raise [MissingArgumentError] If Bugzilla user email is missing
                def fetch(opts)
                    config = KernelWork.config.cve.to_h
                    bz_user = opts[:bugzilla_user] || config[:bugzilla_user]
                    cve_coordinator.fetch(bz_user, force: opts[:force], bz_list: opts[:bz_list])
                    0
                end
            end
        end
    end
end
