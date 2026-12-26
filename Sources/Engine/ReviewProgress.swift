// "1 of 2 approvals" for the CLI. Nil unless two-person review recorded an approval.
import Foundation
import GovernanceKit
import UnderstudyCore

public extension Proposal { var approvalProgress: String? { ReviewGate.progress(approvals) } }
