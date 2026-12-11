import Foundation
import OttoModels

// MARK: Ticket Resource Locks

/// Pure helpers for normalizing and checking mutually-exclusive resource locks declared on
/// tickets (e.g. `["browser"]`, `["workspace:website"]`).
///
/// While a ticket is `.doing`, it holds locks on every normalized key in `ticket.resources`.
/// Any other ticket declaring an overlapping resource is queued in `.todo` with
/// `waitingOnResources` populated, and is dispatched automatically (FIFO by ticket number) as
/// soon as the holder completes, blocks, or is cancelled.
public enum TicketResourceLock {
  public static let maximumResourcesPerTicket = 16

  /// Normalizes raw resource declarations: trims whitespace, lowercases for deterministic
  /// matching, drops empties, deduplicates while preserving order, and caps count.
  public static func normalize(_ raw: [String]?) -> [String] {
    guard let raw, !raw.isEmpty else { return [] }
    var seen = Set<String>()
    var result: [String] = []
    for entry in raw {
      let cleaned =
        entry
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
      result.append(cleaned)
      if result.count == maximumResourcesPerTicket { break }
    }
    return result
  }

  /// Active resource holders among `.doing` tickets (excluding `ticketID` if provided).
  public static func activeHolders(
    in tickets: [Ticket], excluding ticketID: UUID? = nil
  ) -> [String: Ticket] {
    var holders: [String: Ticket] = [:]
    for ticket in tickets where ticket.status == .doing && ticket.id != ticketID {
      for key in normalize(ticket.resources) where holders[key] == nil {
        holders[key] = ticket
      }
    }
    return holders
  }

  /// Returns every conflicting `(resource, holder)` pair for a ticket declaring `resources`.
  public static func conflicts(
    for resources: [String]?, in tickets: [Ticket], excluding ticketID: UUID? = nil
  ) -> [(resource: String, holder: Ticket)] {
    let requested = normalize(resources)
    guard !requested.isEmpty else { return [] }
    let holders = activeHolders(in: tickets, excluding: ticketID)
    return requested.compactMap { key in
      holders[key].map { (resource: key, holder: $0) }
    }
  }
}

extension ApplicationServices {
  /// Queues a ticket in `.todo` when one or more of its declared resources are currently held by
  /// another `.doing` ticket. Returns the updated queued ticket, or `nil` if there is no conflict.
  func queueTicketIfResourceLocked(
    id: UUID,
    for profileID: UUID,
    by actor: Ticket.Party
  ) throws -> Ticket? {
    guard let current = tickets.ticket(id: id) else { throw TicketStore.TicketError.unknown }
    let conflicts = TicketResourceLock.conflicts(
      for: current.resources, in: tickets.all, excluding: current.id)
    guard !conflicts.isEmpty else { return nil }
    let assigneeName = Self.ticketPartyName(.bot(profileID), profiles: agentProfiles.activeProfiles)
    let lockedKeys = conflicts.map(\.resource)
    let detail =
      conflicts
      .map { "\($0.resource) (held by \($0.holder.label))" }
      .joined(separator: ", ")
    return try tickets.update(id: id) { ticket in
      ticket.assigneeProfileID = profileID
      ticket.status = .todo
      ticket.dispatchedAt = nil
      ticket.awaitingGoAhead = nil
      ticket.waitingOnResources = lockedKeys
      ticket.events.append(
        Ticket.Event(
          kind: .note, actor: actor,
          text:
            "Queued for \(assigneeName): waiting for resource lock \(detail). "
            + "Starts automatically when released."))
    }
  }

  /// Releases any resource locks held by `ticket` (now no longer `.doing`) and dispatches the
  /// next queued ticket(s) waiting on those resources in FIFO order.
  func dispatchQueuedTicketsForReleasedResources(of ticket: Ticket) async {
    let released = Set(TicketResourceLock.normalize(ticket.resources))
    guard !released.isEmpty else { return }

    // FIFO by ticket number so earlier queued work gets the lock first.
    let waiting =
      tickets.all
      .filter { candidate in
        candidate.id != ticket.id
          && candidate.isWaitingOnResources
          && !Set(TicketResourceLock.normalize(candidate.resources)).isDisjoint(with: released)
      }
      .sorted { $0.number < $1.number }

    for candidate in waiting {
      // Re-fetch live state in case an earlier iteration already claimed an overlapping resource.
      guard let fresh = tickets.ticket(id: candidate.id),
        fresh.isWaitingOnResources,
        let assigneeID = fresh.assigneeProfileID
      else { continue }
      let remainingConflicts = TicketResourceLock.conflicts(
        for: fresh.resources, in: tickets.all, excluding: fresh.id)
      guard remainingConflicts.isEmpty else {
        _ = try? tickets.update(id: fresh.id) { item in
          item.waitingOnResources = remainingConflicts.map(\.resource)
        }
        continue
      }
      _ = try? tickets.update(id: fresh.id) { item in
        item.waitingOnResources = nil
      }
      _ = try? await assignTicket(id: fresh.id, to: assigneeID, by: fresh.creator)
    }
  }
}
