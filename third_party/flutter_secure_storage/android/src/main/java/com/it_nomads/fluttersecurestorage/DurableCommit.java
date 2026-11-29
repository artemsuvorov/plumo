package com.it_nomads.fluttersecurestorage;

import android.content.SharedPreferences;

/**
 * Plumo patch (see PLUMO.md at the package root): every write of stored
 * values, and of the key and configuration metadata they depend on, is
 * committed synchronously with {@link SharedPreferences.Editor#commit()},
 * and a commit that is not confirmed is an error, never success.
 *
 * <p>Upstream used {@code apply()}, which returns before the data reaches
 * the disk, so a process that ended right after a "successful" write lost
 * it. Every caller runs on the plugin's worker HandlerThread, never on the
 * UI thread, so the blocking disk write is acceptable there.
 *
 * <p>{@code commit() == false} means that persistence is <em>unconfirmed</em>,
 * not that nothing was written: the file may or may not hold the change, and
 * the process's in-memory preferences already hold it. Callers must not
 * trust this store again in the same process (Plumo's Dart adapter refuses
 * every later call until the app restarts).
 */
public final class DurableCommit {
    /** Starts every message of {@link DurableWriteFailedException}; Plumo's Dart adapter matches it. */
    public static final String UNCONFIRMED_MARKER = "PLUMO_PERSISTENCE_UNCONFIRMED";

    private DurableCommit() {
    }

    /**
     * Commits {@code editor} synchronously; throws when Android does not
     * confirm that the change reached the disk.
     */
    public static void require(SharedPreferences.Editor editor, String what) {
        if (!editor.commit()) {
            throw new DurableWriteFailedException(what);
        }
    }

    /**
     * A commit Android did not confirm. The change may or may not be on disk,
     * and is in this process's memory either way.
     */
    public static final class DurableWriteFailedException extends RuntimeException {
        public DurableWriteFailedException(String what) {
            super(UNCONFIRMED_MARKER + ": Android did not confirm that " + what
                    + " reached the disk; it may or may not have been written");
        }
    }
}
