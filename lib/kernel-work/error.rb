module KernelWork

    # Base class for all KernelWork exceptions
    class KernelWorkError < RuntimeError
    end

    # Exception raised when the git branch cannot be determined
    class UnknownBranch < KernelWorkError
        # Initialize a new UnknownBranch error
        # @param path [String] Path where branch detection failed
        def initialize(path)
            super("Failed to detect branch name in #{path}")
        end
    end

    # Exception raised when upstream and SUSE branches do not match
    class BranchMismatch < KernelWorkError
        # Initialize a new BranchMismatch error
        # @param upstream_br [String] Upstream branch name
        # @param suse_br [String] SUSE branch name
        def initialize(upstream_br, suse_br)
            super("Branch mismatch. Linux tree has '#{upstream_br}'. kernel-source has '#{suse_br}'")
        end
    end

    # Exception raised when SCP is aborted by user
    class SCPAbort < KernelWorkError
    end

    # Exception raised when SCP of a patch is skipped by user
    class SCPSkip < KernelWorkError
        # Initialize a new SCPSkip error
        # @param s [String] Message or patch info
        def initialize(s="")
            super("Skipping patch #{s}")
        end
    end

    # Exception when SCP is given a patch that is already applied.
    class SCPAlreadyApplied < KernelWorkError
    end

    # Exception when the user decided to not apply a patch given to SCP
    class SCPNotApplied < KernelWorkError
    end

    # Exception raised when the user requests to queue the whole patch series instead of a single commit
    class SCPQueueSeries < KernelWorkError
        # List of commits in the patch series
        # @return [Array<Commit>]
        attr_reader :series

        # Initialize a new SCPQueueSeries exception
        # @param series [Array<Commit>] The patch series commits
        def initialize(series)
            super("Queuing patch series")
            @series = series
        end
    end

    # Exception raised when git-fixes cannot be fetched
    class GitFixesFetchError < KernelWorkError
    end

    # Exception raised when no mainline tag is found for a SHA
    class NoSuchMainline < KernelWorkError
    end

    # Exception raised when the base kernel version cannot be determined
    class BaseKernelError < KernelWorkError
    end

    # Exception raised when no bug/CVE reference is provided
    class NoRefError < KernelWorkError
        # Initialize a new NoRefError
        def initialize()
            super("No bug/CVE ref provided nor default set")
        end
    end

    # Exception raised when checkpatch fails
    class CheckPatchError < KernelWorkError
        # Initialize a new CheckPatchError
        def initialize()
            super("Patchlist does not apply")
        end
    end

    # Exception raised when a commit is empty
    class EmptyCommitError < KernelWorkError
    end

    # Exception raised when blacklist.conf conflicts cannot be auto-resolved
    class BlacklistConflictError < KernelWorkError
        # Initialize a new BlacklistConflictError
        def initialize()
            super("Cannot auto-resolve blacklist.conf conflicts")
        end
    end

    # Exception raised when a SHA is provided instead of a Commit object
    class ShaNotCommitError < KernelWorkError
        # Initialize a new ShaNotCommitError
        def initialize()
            super("SHA provided instead of KernelWork::Commit objecty")
        end
    end

    # Exception raised when a SHA is not found in the repository
    class ShaNotFoundError < KernelWorkError
        # Initialize a new ShaNotFoundError
        # @param sha [String] The missing SHA
        def initialize(sha)
            super("SHA '#{sha}' was not found in the repository")
        end
    end

    # Exception raised when a required argument is missing
    class MissingArgumentError < KernelWorkError
        # Initialize a new MissingArgumentError
        # @param arg [String] The name of the missing argument
        def initialize(arg)
            super("Missing required argument: #{arg}")
        end
    end

    # Exception raised when a file is not found
    class FileNotFoundError < KernelWorkError
        # Initialize a new FileNotFoundError
        # @param path [String] The path to the missing file
        def initialize(path)
            super("File not found: #{path}")
        end
    end

    # Exception raised when a target file already exists
    class TargetFileExistsError < KernelWorkError
        # Initialize a new TargetFileExistsError
        # @param path [String] The path to the existing file
        def initialize(path)
            super("Target file already exists: #{path}")
        end
    end

    # Exception raised when patch information is invalid or missing
    class PatchInfoError < KernelWorkError
        # Initialize a new PatchInfoError
        # @param msg [String] Error message
        def initialize(msg="Invalid patch information")
            super(msg)
        end
    end

    # Exception raised when patch extraction fails
    class PatchExtractionError < KernelWorkError
        # Initialize a new PatchExtractionError
        # @param msg [String] Error message
        def initialize(msg="Failed to extract patch")
            super(msg)
        end
    end

    # Exception raised when a saved filter is not found
    class SavedFilterNotFoundError < KernelWorkError
        # Initialize a new SavedFilterNotFoundError
        # @param name [String] The missing filter name
        def initialize(name)
            super("Saved filter '#{name}' not found in configuration")
        end
    end

    # Exception thrown when the patch modified subset could not be found
    class PatchSubsetNotFoundError < KernelWorkError
    end

    # Exception raised when bugzilla request fails
    class BugzillaError < KernelWorkError
        # Initialize a new BugzillaError
        # @param res_or_msg [Object, String] Bugzilla request error or message
        def initialize(res_or_msg)
            if res_or_msg.respond_to?(:code) && res_or_msg.respond_to?(:body)
                super("Bugzilla request failed with code #{res_or_msg.code}: #{res_or_msg.body}")
            else
                super(res_or_msg.to_s)
            end
        end
    end

    # Exception raised when Bugzilla request times out
    class BugzillaTimeoutError < BugzillaError
        # Initialize a new BugzillaTimeoutError
        # @param timeout [Integer, Float] The timeout duration in seconds
        def initialize(timeout)
            super("Bugzilla request timed out after #{timeout} seconds")
        end
    end

    # Exception raised when no fix sha is found in a bugzilla report
    class FixShaNotFoundError < KernelWorkError
        # Initialize a new FixShaNotFound
        # @param bug_id [String] Bugzilla bug id
        def initialize(bug_id)
            super("Unable to find Fix SHA for Bug ##{bug_id}")
        end
    end

    # Exception when bug was not found
    class BugNotFoundError < KernelWorkError
    end

    # Exception when bug JSON was not parsable
    class CorruptedJSONError < KernelWorkError
    end

    # Exception raised when REST request fails
    class RestError < KernelWorkError
        # Initialize a new RestError
        # @param query [String] Query type
        # @param res [Object] REST request error
        def initialize(query, res)
            if res.respond_to?(:code) && res.respond_to?(:body)
                super("REST request #{query} failed with code #{res.code}: #{res.body}")
            else
                super("REST request #{query} failed: #{res}")
            end
        end
    end

    # Exception when REST query are triggered but URL is not configured
    class RestURLNotSetError < KernelWorkError
    end

    # Exception raised when a CVE branch state is invalid
    class InvalidCveStateError < KernelWorkError
        # Initialize a new InvalidCveStateError
        # @param state [String] The invalid state value
        def initialize(state)
            super("Invalid CVE state '#{state}'")
        end
    end

    # Exception raised when obsolete configuration keys are detected
    class DeprecatedConfigError < KernelWorkError
        # Initialize a new DeprecatedConfigError
        # @param key [String, Symbol] The obsolete configuration key
        # @param replacement [String, Symbol] The recommended replacement key
        def initialize(key, replacement)
            super("Deprecated configuration key '#{key}' found in configuration. Please update config.yml to use '#{replacement}'.")
        end
    end

    # Exception raised when no test target is configured for the active kernel branch
    class NoTestTargetForBranchError < KernelWorkError
        # Initialize a new NoTestTargetForBranchError
        # @param branch [String] The active branch name
        def initialize(branch)
            super("No test target configured for branch '#{branch}'. Please configure one under 'test.targets' in config.yml.")
        end
    end

    # Exception raised when a requested test target cannot be found in configuration
    class TestTargetNotFoundError < KernelWorkError
        # Initialize a new TestTargetNotFoundError
        # @param target_name [String] Name of the target that was not found
        def initialize(target_name)
            super("Test target '#{target_name}' not found in configuration.")
        end
    end

    # Exception raised when a test target's configured branch does not match current branch
    class TargetBranchMismatchError < KernelWorkError
        # Initialize a new TargetBranchMismatchError
        # @param target_branch [String] The branch configured for the target
        # @param current_branch [String] The current active branch
        def initialize(target_branch, current_branch)
            super("Target branch mismatch: target is configured for '#{target_branch}' but current branch is '#{current_branch}'. Use --force to override.")
        end
    end

    # Exception raised when a deployment or installation command fails
    class InstallExecutionError < KernelWorkError
        # Initialize a new InstallExecutionError
        # @param cmd [String] The command that failed
        # @param status [Integer] The exit status code
        def initialize(cmd, status)
            super("Install command failed with status #{status}: #{cmd}")
        end
    end

    # Backward compatibility alias for InstallExecutionError
    DeployExecutionError = InstallExecutionError

    # Exception raised when refreshing a patch fails in scratch index
    class PatchRefreshError < KernelWorkError
        # Initialize a new PatchRefreshError
        # @param msg [String] Error message
        def initialize(msg="Failed to refresh patch in scratch tree")
            super(msg)
        end
    end

    # Exception raised when applying a delta patch fails
    class DeltaApplyError < KernelWorkError
        # Initialize a new DeltaApplyError
        # @param msg [String] Error message
        def initialize(msg="Failed to apply delta patch")
            super(msg)
        end
    end

end
