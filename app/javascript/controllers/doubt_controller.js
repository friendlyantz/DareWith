import { Controller } from "@hotwired/stimulus"

// Offers "Doubt it" on a friend's check-in while doubts are open, and "Withdraw doubt" to
// whoever doubted it until check-ins close. Cards also arrive through broadcasts that don't
// know who is looking, so this decides in the browser. The server checks again.
export default class extends Controller {
  static targets = ["doubt", "withdraw"]
  static values = { authorId: String, doubterIds: Array, closesAt: String, withdrawClosesAt: String }

  connect() {
    this.refresh()
  }

  // A morph refresh puts back the server's hidden attributes
  refresh() {
    const currentUserId = document.querySelector('meta[name="current-user-id"]')?.content
    const now = new Date()
    const open = currentUserId && currentUserId !== this.authorIdValue && now < new Date(this.closesAtValue)
    const doubted = this.doubterIdsValue.includes(currentUserId)

    this.doubtTarget.hidden = !open || doubted
    this.withdrawTarget.hidden = !doubted || now >= new Date(this.withdrawClosesAtValue)
  }
}
