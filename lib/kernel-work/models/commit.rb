require 'cgi'
require 'open3'

module KernelWork
    # Represents a git commit with utility methods to retrieve metadata
    class Commit < Common

        # @!attribute [r] sha
        #   @return [String] The commit SHA
        # @!attribute [r] orig_tag
        #   @return [String] The original tag that introduced the commit
        # @!attribute [r] git_repo
        #   @return [String] The git repository URL where the commit was introduced (ie maintainer tree)
        # @!attribute [r] path
        #   @return [String] The git repository path
        attr_reader :sha, :orig_tag, :git_repo, :path
        # @!attribute [rw] data
        #   @return [Object] Anonymous data to store in a Commit object
        attr_accessor :data
        # @!attribute [rw] path
        #   @return [Patch] Kernel-source patch object linked to this commit
        attr_accessor :patch
        # @!attribute [rw] extra_desc
        #   @return [String] Extra descriptiont to print in desc()
        attr_accessor :extra_desc
        # @!attribute [rw] series
        #   @return [Array<Commit>, nil] Cached patch series commits or nil if uncomputed
        attr_accessor :series

        # Default max length for a patch file name
        DEFAULT_PATCH_NAMELEN = 64

        # Initialize a new Commit object
        #
        # @param sha [String] The commit SHA
        # @param subject [String, nil] The commit subject (optional)
        # @param patch_id [String, nil] The patch ID (optional)
        # @param path [String, nil] The git repository path (defaults to KernelWork.config.linux_git)
        # @param extra_desc [String, nil] Additional description text (optional)
        # @param data [Object, nil] Associated arbitrary data or CVE object (optional)
        # @param series [Array<Commit>, nil] Cached patch series commits (optional)
        # @param message [String, nil] Commit message (optional)
        # @param author [String, nil] Commit author (optional)
        # @param commit_time [Integer, nil] Commit time (optional)
        # @param safe_sha [Boolean] If true, assume sha is valid full length SHA (optional)
        def initialize(sha, path: nil, subject: nil, patch_id: nil, extra_desc: nil, data: nil, series: nil, message: nil, author: nil, commit_time: nil, safe_sha: false)
            @path = path || KernelWork.config.linux_git
            @sha = sha
            @subject = subject
            @patch_id = patch_id
            @extra_desc = extra_desc
            @data = data
            @series = series
            @message = message
            @author = author
            @commit_time = commit_time
            @patchname = []
            @f_sha = @sha if safe_sha == true
        end

        # Retrieve the subject of the commit
        #
        # @return [String] The commit subject
        # @raise [ShaNotFoundError] If the SHA is not found
        def subject()
            return @subject if @subject != nil

            begin
                desc=runGit("log -n1  --format=oneline --no-decorate #{@sha}",
                            silent_err: true)
                desc =~ /^[0-9a-f]+\s+(.*)$/
                @subject = $1
            rescue
                raise ShaNotFoundError.new(@sha)
            end
            return @subject
        end

        # Retrieve the patch ID of the commit
        #
        # @return [String] The patch ID
        # @raise [ShaNotFoundError] If the SHA is not found
        def patch_id()
            return @patch_id if @patch_id != nil

            begin
                @patch_id = runGit("format-patch -1 #{@sha} --no-signature --stdout | " +
                                   "git patch-id | awk '{ print $1}'",
                                   silent_err: true).chomp()
            rescue
                raise ShaNotFoundError.new(@sha)
            end
            return @patch_id
        end

        # Retrieve the full SHA of the commit
        #
        # @return [String] The full SHA
        # @raise [ShaNotFoundError] If the SHA is not found
        def f_sha()
            return @f_sha if @f_sha != nil
            begin
                @f_sha = runGit("rev-parse #{@sha}")
                return @f_sha
            rescue
                raise ShaNotFoundError.new(@sha)
            end
        end

        # Return a description of the commit (short SHA + subject)
        #
        # @return [String] Description string
        def desc()
            "#{@sha[0..11]} (\"#{subject()}\")" + (@extra_desc != nil ? " #{extra_desc}" : "")
        end

        # Check if the commit info is valid and present in tags or maintainer branches
        #
        # @param ignore_tag [Boolean] Whether to ignore missing tags
        # @return [void]
        # @raise [PatchInfoError] If commit is not in any tag/repo and ignore_tag is false
        def check_patch_info(ignore_tag: false)
            f_sha
            get_mainline

            if @orig_tag == nil
                if ignore_tag != true
                    raise PatchInfoError.new("Commit is not contained in any tag nor maintainer repo")
                else
                    @f_sha = ""
                    @orig_tag = "Never, in-house patch"
                end
            end
        end

        # Retrieve the patch filename without 0001- prefix, generating it cleanly from commit metadata
        # @param len [Integer] Max filename length
        # @return [String] The patch filename without 0001- prefix
        def patchname(len = DEFAULT_PATCH_NAMELEN)
            return @patchname[len] if @patchname[len] != nil

            slug = runGit("log -1 --format=%f #{sha}")
            max_slug = len > 12 ? (len - 12) : len
            trimmed_slug = slug[0...max_slug]

            @patchname[len] = "#{trimmed_slug}.patch"
        end

        # Retrieve formatted patch content directly from git stdout without disk side-effects
        # @return [String] Formatted patch output
        def format_patch_content
            runGit("format-patch -1 --no-signature --stdout #{sha}")
        end

        # Export a physical patch file on disk (used for visual diffing with meld)
        # @param dir [String, nil] Target directory (defaults to commit.path)
        # @return [String] Path to generated patch file
        def export_patch_file(dir = nil)
            out_dir = dir ? "-o #{dir} " : ""
            runGit("format-patch -1 --no-signature #{out_dir}#{sha}")
        end

        # Retrieve the comit message, generating it if necessary
        #
        # @return [String] The commit message
        def message()
            return @message if @message != nil
            @message = runGit("log -n1 --format=%B #{@sha}", silent_err: true)

            return @message
        end

        # Return the commit time of the Commit
        #
        # @return [Integer] The commit time
        def commit_time()
            return @commit_time if @commit_time != nil

            @commit_time = runGit("log -n 1 --format=%ct #{@sha}",
                                silent_err: true,
                                catch_err: true).strip.to_i rescue 0
            return @commit_time
        end

        # Check if the ref provided is an ancestor of this commit
        #
        # @param ref [String] Ref to name to check
        # @return [bool] True is ref is an ancestor, false if not
        def is_ancestor?(ref)
            begin
                runGit("merge-base --is-ancestor #{@sha} #{ref}",
                       silent_err: true)
                return true
            rescue
            end
            return false
        end

        # Return the commit author
        #
        # @return [Integer] The commit author
        def author()
            return @author if @author != nil
            @author = runGit("log -n 1 --format=%ae #{@sha}",
                           silent_err: true,
                           catch_err: true).strip
            return @author
        end

        # Extract SHAs of commits fixed by this commit from the "Fixes:" tags in the commit message
        #
        # @return [Array<String>] List of fixed commit SHAs
        def fixes_shas()
            return @fixes_shas if @fixes_shas != nil
            @fixes_shas = []
            begin
                message().each_line do |line|
                    if line =~ /Fixes:\s*([0-9a-f]{12,40})/i
                        @fixes_shas << $1
                    end
                end
            rescue
                # Ignore errors and return empty list
            end
            @fixes_shas
        end

        # String representation of the commit
        #
        # @return [String] SHA and subject
        def to_s
            if @subject
                "#{@sha} ##{@subject}"
            else
                @sha
            end
        end

        # Equality check
        #
        # @param other [Commit, String] Another commit object or SHA string
        # @return [Boolean] True if SHAs match
        def ==(other)
            if other.is_a?(Commit)
                @sha == other.sha
            elsif other.is_a?(String)
                @sha == other
            else
                false
            end
        end

        # Equality check for Hash and Array#uniq
        #
        # @param other [Object] Another object
        # @return [Boolean] True if equal
        def eql?(other)
            self == other
        end

        # Hash code based on commit SHA
        #
        # @return [Integer] Hash code
        def hash
            @sha.hash
        end

        private

        # Attempt to find the mainline tag or maintainer branch containing the commit
        #
        # @return [void]
        def get_mainline()
            begin
                @orig_tag = runGit("describe --contains --match 'v*' #{@sha}").gsub(/~.*/, '')
            rescue
                 log(:INFO, "Commit not in any tag. Trying to find a maintainer branch")

                 remote_branches=runGit("branch -a --contains #{@sha}").split("\n").
                                     each().grep(/remotes\//).map(){|x|
                     x.lstrip.split(/[ \t]/)[0].gsub(/remotes\//,'')}.
                                     each(){|r|
                     idx = KernelWork.config.linux.maintainer_branches.index(r)
                     next if idx ==nil

                     log(:INFO, "Found it in #{KernelWork.config.linux.maintainer_branches[idx]}")
                     @orig_tag = "Queued in subsystem maintainer repository"
                     remote=KernelWork.config.linux.maintainer_branches[idx].gsub(/\/.*/,'')
                     @git_repo=runGit("config remote.#{remote}.url")
                     return
                 }
            end
        end
    end
end
