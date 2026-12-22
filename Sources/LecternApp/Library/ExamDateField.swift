import LecternCore
import SwiftUI

/// The exam date as one text field that takes most ways to write a date, with a month calendar next to it.
struct ExamDateField: View {
    @Binding var date: Date?
    /// False while the field holds text that isn't a date.
    @Binding var valid: Bool
    let today: Date
    @State private var text = ""
    @State private var open = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("29.1.\(String(Calendar.current.component(.year, from: today) + 1))", text: $text)
                    .textFieldStyle(.plain).focused($focused).accessibilityLabel("Exam date")
                if !text.isEmpty {
                    Button("Clear") { set(nil) }.buttonStyle(QuietButtonStyle()).accessibilityLabel("Clear exam date")
                }
                Button { open.toggle() } label: { Image(systemName: "calendar").frame(width: 20) }
                    .buttonStyle(QuietButtonStyle()).help("Pick a date").accessibilityLabel("Pick the exam date")
                    .popover(isPresented: $open, arrowEdge: .bottom) {
                        MonthCalendar(selection: date, today: today) { day in
                            set(day)
                            open = false
                        }
                    }
            }
            .frame(height: 20).lecternField(size: .lg, focus: $focused)
            Text(valid || focused ? "Sets the pace: lectures per week to finish in time." : "That isn’t a date. Try 29.1.2027 or 29 Jan.")
                .font(Theme.small).foregroundStyle(valid || focused ? Theme.quiet : Theme.bad)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { text = label(date) }
        .onChange(of: text) { if focused { read() } }
        .onChange(of: focused) { if !focused && valid { text = label(date) } }
    }

    private func label(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? ""
    }

    private func set(_ value: Date?) {
        date = value
        valid = true
        text = label(value)
    }

    private func read() {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty { date = nil; valid = true; return }
        let exam = ExamDate(typed: typed, today: today)
        valid = exam != nil
        if let exam { date = exam.date(in: .current) }
    }
}

private struct MonthCalendar: View {
    let selection: Date?
    let today: Date
    let choose: (Date) -> Void
    @State private var month: Date

    private var calendar: Calendar { .current }

    init(selection: Date?, today: Date, choose: @escaping (Date) -> Void) {
        self.selection = selection
        self.today = today
        self.choose = choose
        _month = State(initialValue: selection ?? today)
    }

    /// Six weeks, so the popover keeps its size from month to month.
    private var days: [Date] {
        guard let first = calendar.dateInterval(of: .month, for: month)?.start else { return [] }
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - lead, to: first) }
    }

    private var weekdays: [String] {
        let names = calendar.shortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(names[start...] + names[..<start])
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(month.formatted(.dateTime.month(.wide).year())).font(Theme.heading(14, weight: .semibold))
                Spacer()
                step(-1, icon: "chevron.left", label: "Previous month")
                step(1, icon: "chevron.right", label: "Next month")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 7), spacing: 2) {
                ForEach(weekdays, id: \.self) { name in
                    Text(name).font(Theme.caption).foregroundStyle(Theme.quiet).frame(height: 22).accessibilityHidden(true)
                }
                ForEach(days, id: \.self) { dayButton($0) }
            }
        }
        .padding(16).background(Theme.surface)
    }

    private func step(_ value: Int, icon: String, label: String) -> some View {
        Button { month = calendar.date(byAdding: .month, value: value, to: month) ?? month } label: {
            Image(systemName: icon).frame(width: 12)
        }.buttonStyle(SecondaryButtonStyle(size: .sm)).accessibilityLabel(label)
    }

    private func dayButton(_ day: Date) -> some View {
        let chosen = selection.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let muted = !calendar.isDate(day, equalTo: month, toGranularity: .month) || day < calendar.startOfDay(for: today)
        return Button { choose(day) } label: {
            Text("\(calendar.component(.day, from: day))")
                .font(Theme.body.weight(chosen || isToday ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(chosen ? Theme.onAccent : muted ? Theme.faint : Theme.ink)
                .frame(width: 34, height: 32)
                .background(chosen ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(isToday && !chosen ? Theme.borderStrong : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
