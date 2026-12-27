# Reading another app's database

Load rows whose fields are JSON, that refer to each other, and of which only some are released.

## Overview

The examples use a table `cards` with the columns `id`, `type`, `title`, `trashed` and `fields`, a JSON object. The table
`released` holds the cards that others may see.

### Keep numbers exact

`json_extract` and `->>` turn a decimal number into REAL, which is refused, because it may already be rounded. Select the
JSON itself with `->` and declare the column as ``RecordColumn/Kind/json``. `19.90` then stays `19.90`.

```sql
SELECT id, fields -> '$.price' AS price FROM cards WHERE type = 'book' ORDER BY id
```

The source refuses what a query does not declare. The operators `->` and `->>` count as functions, and `json_each` counts as
a table: `functions: ["->"]`, `otherTables: ["json_each"]`.

### Leave out what is not released

A reference to a missing entry refuses the whole load. If a card may refer to one that is in the trash or not released,
cut the list in the query, and tell the person what was left out:

```sql
SELECT id, (SELECT json_group_array(one.value ->> '$.card')
            FROM json_each(cards.fields, '$.authors') AS one
            WHERE one.value ->> '$.card' IN (SELECT card FROM released)) AS authors
FROM cards WHERE id IN (SELECT card FROM released) ORDER BY id
```

Do not hide a missing target that should be there. Select its ID and let the load report it.

### One collection for all targets

A reference has exactly one target collection. If cards of any type can be a target, load all of them into one collection
`cards` as well, and each type into a collection of its own with the same IDs.

### Name the database in the revision

A counter is unique only within its file. Return the identifier of the database with it, such as `box-1:41`:

```sql
SELECT (SELECT value FROM meta WHERE key = 'id') || ':' || (SELECT value FROM meta WHERE key = 'revision')
```

Every commit that changes the counter needs a new release, also one that touches no released card. If the other app writes
often, let it export a sealed copy of the released rows and open that with the mode `.immutable`.
