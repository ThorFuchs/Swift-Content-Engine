import ContentEngine
import SQLiteSwift
import SQLiteSwiftModels

extension SQLiteContentSource {
    /// A signal for every commit through `store` that changes the revision of this source.
    ///
    /// `store` has to write the database that this source reads. The signal reads the revision after each batch that
    /// touches one of the tables of ``RevisionQuery``, and reports it if it is another one. Batches for other tables
    /// cost nothing.
    ///
    /// Writes with raw SQL, through another store or by another process are not seen. Call `store.requestResync()`
    /// or ``ContentEngine/LiveContent/check()`` after them, or leave them to the timer of ``ContentEngine/RefreshPolicy``.
    /// The signal ends when the store is closed.
    public func changes(in store: SQLiteModelStore, timeout: Duration = .seconds(30)) -> ContentSignal {
        let limits = SQLiteOperationLimits(timeout: timeout, maxInstructions: maxInstructions)
        return ContentSignal(store.projection(reading: revision.tables, limits: limits) { [revision] (tx) throws(SQLiteError) in
            // Compared only. A value that is no valid revision is refused by the capture that follows.
            try tx.queryRaw(revision.sql, limits: SQLiteQueryLimits(maxRows: 2, maxBytes: min(1024, tx.limits.hardMaxResultBytes)))
                .map(\.values)
        })
    }
}
