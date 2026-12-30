#if QUICKREPLY_UI_TEST
    import Foundation
    import QuickReplyCore

    func configureTerminationSaveTest(_ store: PhraseStore) {
        guard ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_PENDING_WRITE"] == "1",
            let directory = UITestMode.savePanelDirectory(),
            store.fileURL == directory.appendingPathComponent("phrases.json")
        else { return }

        let file = store.fileURL
        store.savesInBackground = true
        store.beforeTestWrite = {
            // The sandboxed runner can hold a read lock but cannot create a signal file here.
            guard let handle = try? FileHandle(forReadingFrom: file) else { return }
            defer { try? handle.close() }
            let descriptor = handle.fileDescriptor
            guard flock(descriptor, LOCK_EX | LOCK_NB) == -1, errno == EWOULDBLOCK else { return }
            do {
                try Data().write(to: directory.appendingPathComponent("write-started"))
            } catch { return }
            _ = flock(descriptor, LOCK_EX)
        }
        store.didEnqueueTestWait = {
            try? Data().write(to: directory.appendingPathComponent("waiting-for-writes"))
        }
    }
#endif
