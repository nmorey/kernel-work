module KernelWork
    # Represents a pending patch action in apply_pending
    class PendingPatch
        # Action type (:new, :refreshed, :revert, :apply, :delta)
        # @return [Symbol]
        attr_accessor :type

        # Relative or local patch path (e.g. patches.suse/foo.patch)
        # @return [String, nil]
        attr_accessor :pname

        # Full path to patch file
        # @return [String, nil]
        attr_accessor :patch_path

        # Order index in series.conf
        # @return [Integer, nil]
        attr_accessor :order_index

        # Linux commit SHA associated with the patch (for refreshed/revert)
        # @return [String, nil]
        attr_accessor :lin_sha

        # Kernel-source commit SHA where the patch was added/edited
        # @return [String, nil]
        attr_accessor :kern_sha

        # Old blob SHA in kernel-source (at up_ref)
        # @return [String, nil]
        attr_accessor :old_blob_sha

        # New blob SHA in kernel-source (at HEAD/working tree)
        # @return [String, nil]
        attr_accessor :new_blob_sha

        # Computed delta patch content
        # @return [String, nil]
        attr_accessor :delta_content

        # Initialize a new PendingPatch object
        # @param type [Symbol] Action type (:new, :refreshed, :revert, :apply, :delta)
        # @param pname [String, nil] Relative patch name
        # @param patch_path [String, nil] Full path to the patch file
        # @param order_index [Integer, nil] Index position in series.conf
        # @param lin_sha [String, nil] Associated Linux commit SHA
        # @param kern_sha [String, nil] Kernel-source commit SHA
        # @param old_blob_sha [String, nil] Old blob SHA in kernel-source
        # @param new_blob_sha [String, nil] New blob SHA in kernel-source
        # @param delta_content [String, nil] Computed delta patch content
        def initialize(type:, pname: nil, patch_path: nil, order_index: nil,
                       lin_sha: nil, kern_sha: nil, old_blob_sha: nil, new_blob_sha: nil,
                       delta_content: nil)
            @type = type
            @pname = pname
            @patch_path = patch_path
            @order_index = order_index
            @lin_sha = lin_sha
            @kern_sha = kern_sha
            @old_blob_sha = old_blob_sha
            @new_blob_sha = new_blob_sha
            @delta_content = delta_content
        end

        # @return [Boolean] True if action is a newly introduced patch
        def new?
            @type == :new
        end

        # @return [Boolean] True if action represents a refreshed patch
        def refreshed?
            @type == :refreshed
        end

        # @return [Boolean] True if action represents a revert
        def revert?
            @type == :revert
        end

        # @return [Boolean] True if action represents a standard git am apply
        def apply?
            @type == :apply
        end

        # @return [Boolean] True if action represents applying a virtual delta patch
        def delta?
            @type == :delta
        end

        # Check if the delta content is empty (e.g. only metadata/references changed)
        # @return [Boolean]
        def empty_delta?
            @delta_content.nil? || @delta_content.strip.empty? || @delta_content.strip == "# EMPTY_DELTA"
        end
    end
end
