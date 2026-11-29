package com.it_nomads.fluttersecurestorage;

import android.content.SharedPreferences;

/**
 * Plumo patch (see PLUMO.md at the package root): every write of stored
 * values, and of the key and configuration metadata they depend on, is
 * committed synchronously with {@link SharedPreferences.Editor#commit()},
 * and a failed commit is an error, never success.
 *
 * <p>Upstream used {@code apply()}, which returns before the data reaches
 * the disk, so a process that ended right after a "successful" write lost
 * it. Every caller runs on the plugin's worker HandlerThread, never on the
 * UI thread, so the blocking disk write is acceptable there.
 */
public final class DurableCommit {
    private DurableCommit() {
    }

    /**
     * Commits {@code editor} synchronously; throws when Android reports that
     * the change did not reach the disk.
     */
    public static void require(SharedPreferences.Editor editor, String what) {
        if (!editor.commit()) {
            throw new DurableWriteFailedException(what);
        }
    }

    /** A commit that Android reported as failed. Nothing is assumed stored. */
    public static final class DurableWriteFailedException extends RuntimeException {
        public DurableWriteFailedException(String what) {
            super("Secure storage could not durably write " + what);
        }
    }
}
