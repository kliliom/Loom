// The predicates that must type-check within the budget of `03-query-dsl.md` §6.5: 200 ms for one
// expression. `.bin/type-check-budget` compiles this file with
// `-Xfrontend -warn-long-expression-type-checking=200` and fails on any warning (§11,
// `TypeCheckerBudgetTests`). The numbers in the comments count the predicates the test plan lists.
// `LeftJoinedFixtures.swift` holds the predicate over left-joined operands that is over the budget.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
  var nick: String?
  var age: Int?
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var note: String?
  var quota: Int?
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

// MARK: 30 representative predicates within rule 28 (at most five operator comparisons per closure)

/// 1 to 8: non-optional operands in `where`.
func nonOptionalPredicates(db: Database, user: User, file: File, low: Int, high: Int) {
  // 1
  _ = db.from(UserFile.self).where { $0.size > 1024 }
  // 2
  _ = db.from(UserFile.self).where { $0.size > 1024 && $0.count > 0 }
  // 3
  _ = db.from(UserFile.self).where { $0.userID == user.id && $0.fileID == file.id }
  // 4
  _ = db.from(UserFile.self).where { $0.size > low && $0.size < high && $0.count != 0 }
  // 5
  _ = db.from(UserFile.self).where {
    $0.userID == user.id && $0.fileID != file.id && $0.size >= low && $0.count <= high
  }
  // 6: five comparisons with typed values
  _ = db.from(UserFile.self).where {
    $0.userID == user.id || $0.fileID == file.id || $0.size > high || $0.count > high || $0.size < low
  }
  // 7: five comparisons with integer literals
  _ = db.from(UserFile.self).where {
    $0.size > 1 && $0.size < 100 && $0.count >= 2 && $0.count <= 50 && $0.size != 7
  }
  // 8
  _ = db.from(UserFile.self).where { ($0.size > 1024 || $0.count == 0) && $0.userID != user.id }
}

/// 9 to 15: optional operands in `where`.
func optionalPredicates(db: Database, nick: String?, age: Int?, note: String, low: Int, high: Int) {
  // 9
  _ = db.from(User.self).where { $0.nick == nil }
  // 10
  _ = db.from(User.self).where { $0.nick != nil && $0.age > 18 }
  // 11: optional columns with optional values
  _ = db.from(User.self).where { $0.nick == nick && $0.age == age }
  // 12
  _ = db.from(UserFile.self).where { $0.note == nil || $0.quota > 10 || $0.quota < 0 }
  // 13
  _ = db.from(User.self).where { $0.age >= 18 && $0.age <= 65 && $0.nick != nil && $0.name != "" }
  // 14: five comparisons, four of them over optional columns
  _ = db.from(UserFile.self).where {
    $0.quota > low && $0.quota < high && $0.note != nil && $0.note != note && $0.size >= low
  }
  // 15
  _ = db.from(User.self).where { $0.nick.is(nick) && $0.age != 0 && $0.nick.like("a%") }
}

/// 16 to 22: left-joined operands in `where`.
func leftJoinedPredicates(db: Database, user: User, name: String) {
  // 16
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.where { $1.size > 10 }
  // 17
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.where { $1.id == nil }
  // 18
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.where { $1.size < 10 || $1.id == nil }
  // 19
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
    .where { $0.name == name && $1.size > 1 && $1.count < 5 }
  // 20
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
    .where { $0.name != name && $1.note == nil && $1.quota > 1 && $1.userID == user.id }
  // 21: five comparisons over left-joined columns
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
    .where { $1.size > 1 && $1.size < 100 && $1.count >= 2 && $1.count <= 50 && $1.userID == user.id }
  // 22
  _ = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
    .leftJoin(Attributes.self) { $0.id == $2.userFileID }
    .where { $2.key == nil && $1.path.like("a%") && $2.value != name }
}

/// 23 to 26: aggregate operands in `having`.
func aggregatePredicates(db: Database, low: Int) {
  // 23
  _ = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
    .having { $0.size.sum() > 10 }
  // 24
  _ = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
    .having { $0.size.sum() > low && $0.count.max() < 5 }
  // 25: five comparisons over aggregates
  _ = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
    .having {
      $0.size.sum() > 10 && $0.size.max() < 100 && $0.count.min() >= 2 && $0.count.sum() <= 50 && $0.size.min() != 7
    }
  // 26: aggregates of left-joined columns. `ifNull` first: the `sum()` of an optional column is an
  // optional of an optional, which no operator compares.
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
    .select { ($0.id, $1.size.ifNull(0).sum()) }.group { user, _ in [user.id] }
    .having { $1.size.ifNull(0).sum() > 10 && $1.count.ifNull(0).max() < low }
}

/// 27 to 30: `on` closures.
func joinPredicates(db: Database, key: String, path: String) {
  // 27
  _ = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
  // 28
  _ = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id && $1.path != "" && $0.size > 0 }
  // 29: five comparisons in the `on` closure of a second join
  _ = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
    .join(Attributes.self) {
      $0.id == $2.userFileID && $2.key == key && $2.value != "" && $0.size > 1 && $1.path != path
    }
  // 30: an earlier left-joined table is lifted in a later `on` closure
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
    .leftJoin(Attributes.self) { $1.id == $2.userFileID && $2.key == key && $1.size > 1 && $0.name != "" }
}

// MARK: A 6-term and an 8-term `||` predicate, each written three ways

func sixTerms(db: Database, user: User, file: File) {
  // Named comparisons joined with `.or`.
  _ = db.from(UserFile.self).where {
    $0.size.lt(10).or($0.count.lt(10)).or($0.size.eq(0)).or($0.userID.eq(user.id)).or($0.fileID.eq(file.id))
      .or($0.size.gt(4096))
  }
  // Named comparisons joined with `||`.
  _ = db.from(UserFile.self).where {
    $0.size.lt(10) || $0.count.lt(10) || $0.size.eq(0) || $0.userID.eq(user.id) || $0.fileID.eq(file.id)
      || $0.size.gt(4096)
  }
  // Operator comparisons bound to constants of at most five.
  _ = db.from(UserFile.self).where { c in
    let small = c.size < 10 || c.count < 10 || c.size == 0
    let mine = c.userID == user.id || c.fileID == file.id || c.size > 4096
    return small || mine
  }
}

func eightTerms(db: Database, user: User, file: File) {
  // Named comparisons joined with `.or`.
  _ = db.from(UserFile.self).where {
    $0.size.lt(10).or($0.count.lt(10)).or($0.size.eq(0)).or($0.count.eq(0)).or($0.userID.eq(user.id))
      .or($0.fileID.eq(file.id)).or($0.size.gt(4096)).or($0.count.gt(100))
  }
  // Named comparisons joined with `||`.
  _ = db.from(UserFile.self).where {
    $0.size.lt(10) || $0.count.lt(10) || $0.size.eq(0) || $0.count.eq(0) || $0.userID.eq(user.id)
      || $0.fileID.eq(file.id) || $0.size.gt(4096) || $0.count.gt(100)
  }
  // Operator comparisons bound to constants of at most five.
  _ = db.from(UserFile.self).where { c in
    let small = c.size < 10 || c.count < 10 || c.size == 0 || c.count == 0
    let mine = c.userID == user.id || c.fileID == file.id || c.size > 4096 || c.count > 100
    return small || mine
  }
}

// MARK: A conjunction of twelve operator comparisons split over six `where` calls

func twelveComparisons(db: Database, user: User, file: File, low: Int, high: Int) {
  _ = db.from(UserFile.self)
    .where { $0.userID == user.id && $0.fileID != file.id }
    .where { $0.size > low && $0.size < high }
    .where { $0.count >= low && $0.count <= high }
    .where { $0.size != 7 && $0.count != 7 }
    .where { $0.note != nil && $0.quota > low }
    .where { $0.quota < high && $0.count != 9 }
}

// MARK: 24 and 48 named comparisons (requirement 17)

func namedNonOptional(db: Database, user: User, file: File) {
  // 24
  _ = db.from(UserFile.self).where {
    $0.size.lt(1).or($0.count.lt(1)).or($0.size.eq(2)).or($0.count.eq(2)).or($0.userID.eq(user.id))
      .or($0.fileID.eq(file.id)).or($0.size.gt(3)).or($0.count.gt(3))
      .or($0.size.lte(4)).or($0.count.lte(4)).or($0.size.neq(5)).or($0.count.neq(5)).or($0.userID.neq(user.id))
      .or($0.fileID.neq(file.id)).or($0.size.gte(6)).or($0.count.gte(6))
      .or($0.size.lt(7)).or($0.count.lt(7)).or($0.size.eq(8)).or($0.count.eq(8)).or($0.userID.eq(user.id))
      .or($0.fileID.eq(file.id)).or($0.size.gt(9)).or($0.count.gt(9))
  }
  // 48
  _ = db.from(UserFile.self).where {
    $0.size.lt(1).or($0.count.lt(1)).or($0.size.eq(2)).or($0.count.eq(2)).or($0.userID.eq(user.id))
      .or($0.fileID.eq(file.id)).or($0.size.gt(3)).or($0.count.gt(3))
      .or($0.size.lte(4)).or($0.count.lte(4)).or($0.size.neq(5)).or($0.count.neq(5)).or($0.userID.neq(user.id))
      .or($0.fileID.neq(file.id)).or($0.size.gte(6)).or($0.count.gte(6))
      .or($0.size.lt(7)).or($0.count.lt(7)).or($0.size.eq(8)).or($0.count.eq(8)).or($0.userID.eq(user.id))
      .or($0.fileID.eq(file.id)).or($0.size.gt(9)).or($0.count.gt(9))
      .and($0.size.lt(11)).and($0.count.lt(11)).and($0.size.eq(12)).and($0.count.eq(12)).and($0.userID.eq(user.id))
      .and($0.fileID.eq(file.id)).and($0.size.gt(13)).and($0.count.gt(13))
      .and($0.size.lte(14)).and($0.count.lte(14)).and($0.size.neq(15)).and($0.count.neq(15))
      .and($0.userID.neq(user.id)).and($0.fileID.neq(file.id)).and($0.size.gte(16)).and($0.count.gte(16))
      .and($0.size.lt(17)).and($0.count.lt(17)).and($0.size.eq(18)).and($0.count.eq(18)).and($0.userID.eq(user.id))
      .and($0.fileID.eq(file.id)).and($0.size.gt(19)).and($0.count.gt(19))
  }
}

func namedOptional(db: Database, nick: String?, age: Int?, note: String, quota: Int) {
  // 24: optional columns of `User`, and columns of a left-joined `UserFile`, which are lifted to optional
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }.where {
    $0.nick.eq("a").or($0.age.lt(1)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(2)).or($1.count.lte(2))
      .or($0.nick.eq("b")).or($0.age.lt(3)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(4)).or($1.count.lte(4))
      .or($0.nick.eq("c")).or($0.age.lt(5)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(6)).or($1.count.lte(6))
  }
  // 48
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }.where {
    $0.nick.eq("a").or($0.age.lt(1)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(2)).or($1.count.lte(2))
      .or($0.nick.eq("b")).or($0.age.lt(3)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(4)).or($1.count.lte(4))
      .or($0.nick.eq("c")).or($0.age.lt(5)).or($0.nick.neq(nick)).or($0.age.gte(age)).or($0.nick.eq(note))
      .or($1.size.gt(quota)).or($1.size.lt(6)).or($1.count.lte(6))
      .and($0.nick.eq("d")).and($0.age.lt(7)).and($0.nick.neq(nick)).and($0.age.gte(age)).and($0.nick.eq(note))
      .and($1.size.gt(quota)).and($1.size.lt(8)).and($1.count.lte(8))
      .and($0.nick.eq("e")).and($0.age.lt(9)).and($0.nick.neq(nick)).and($0.age.gte(age)).and($0.nick.eq(note))
      .and($1.size.gt(quota)).and($1.size.lt(10)).and($1.count.lte(10))
      .and($0.nick.eq("f")).and($0.age.lt(11)).and($0.nick.neq(nick)).and($0.age.gte(age)).and($0.nick.eq(note))
      .and($1.size.gt(quota)).and($1.size.lt(12)).and($1.count.lte(12))
  }
}
