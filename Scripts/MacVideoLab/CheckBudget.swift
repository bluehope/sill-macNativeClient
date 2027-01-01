@main
enum CheckBudget {
    static func main() {
        var b = AgeBudget()
        b.sent(1,now:0)
        precondition(!b.blocked(now:0.2))
        precondition(b.received(999,now:0.2) == nil)
        precondition(b.received(1,now:0.25) == 0.25)
        for i in 2...5 { b.sent(Double(i),now:0.3) }
        precondition(b.blocked(now:0.301))
        precondition(b.received(3,now:0.302) != nil)
        precondition(b.received(2,now:0.303) == nil)
        precondition(!b.blocked(now:0.31))
        precondition(b.blocked(now:0.41))
        precondition(!b.blocked(now:1.31))
        precondition(!b.blocked(now:5.31))
        precondition(b.outstanding == nil)
        print("PASS: startup, unknown, four outstanding, cumulative, age, retry, fallback")
    }
}
