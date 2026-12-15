package com.example.communication_platform

// Host tests use channel identities and a controllable main looper.
fun main() {
    val failures = mutableListOf<String>()
    fun verify(name: String, test: () -> Unit) {
        try { test() } catch (error: Exception) { failures.add(name) }
    }
    val background = "communication_platform/background_delivery"
    val service = "communication_platform/sustained_delivery"

    verify("scheduled drain uses the scheduler on the sustained engine") {
        val channels = DeliveryChannels(true, { background }, { service })
        check(channels.lifecycle == service)
        check(channels.catchUp == background)
    }
    verify("cold catch-up installs service control for reconciliation") {
        val installed = mutableListOf<String>()
        val channels = DeliveryChannels(false, { background.also(installed::add) }, { service.also(installed::add) })
        check(installed.toSet() == setOf(background, service))
        check(channels.lifecycle == background)
    }
    verify("activity leaves before the displaced service finishes") {
        val owners = DeliveryOwners<Any>()
        val screen = Any()
        var running = true
        var starts = 0
        val start = { if (!running && owners.foreground == null) starts++; Unit }
        owners.attach(screen, true) { check(running) }
        owners.detach(screen, start)
        check(starts == 0)
        check(!owners.route(false, Any(), { error("drain on displaced owner") }, { error("overlap") }))
        running = false
        owners.sustainedFinished(start)
        check(starts == 1)
        owners.sustainedFinished(start)
        check(starts == 1)
    }
    verify("ordinary completion and stopped service stay idle") {
        val owners = DeliveryOwners<Any>()
        val screen = Any()
        var starts = 0
        var serviceUp = true
        val start = { if (serviceUp) starts++; Unit }
        owners.sustainedFinished(start)
        owners.attach(screen, true) {}
        serviceUp = false
        owners.detach(screen, start)
        owners.sustainedFinished(start)
        serviceUp = true
        owners.sustainedFinished(start)
        check(starts == 0)
    }
    verify("single owner, priority and stale detach") {
        val owners = DeliveryOwners<Any>()
        val screen = Any()
        val socket = Any()
        val calls = mutableListOf<Any>()
        var cold = 0
        fun tick(busy: Boolean, sustained: Any?) =
            owners.route(busy, sustained, { calls.add(it) }, { cold++; true })
        check(tick(false, null))
        check(!tick(true, null))
        check(tick(false, socket))
        owners.attach(screen, true) {}
        owners.detach(Any()) { error("stale detach") }
        check(!tick(false, socket))
        check(tick(false, null))
        check(calls == listOf(socket, screen) && cold == 1)
    }
    verify("drain, cancellation, timeout and late results settle once") {
        val ticks = DeliveryTick<String>()
        val replies = mutableListOf<() -> Unit>()
        val deadlines = mutableListOf<Runnable>()
        var completed = 0
        fun begin() = ticks.begin(background, { deadlines.add(it) }, { deadlines.remove(it) },
            { channel, method, done ->
                check(channel == background && method == "runCatchUp")
                replies.add(done)
            }, { completed++ })
        check(begin() && completed == 0)
        check(!begin())
        replies.first()()
        check(completed == 1 && deadlines.isEmpty())
        check(begin())
        ticks.cancel()
        check(begin())
        replies[1]()
        check(completed == 2)
        deadlines.single().run()
        replies.last()()
        check(completed == 3 && deadlines.isEmpty())
        check(ticks.begin(background, {}, {}, { _, _, _ -> error("engine gone") }, { completed++ }))
        check(completed == 4)
    }
    check(failures.isEmpty()) { failures.joinToString() }
}
