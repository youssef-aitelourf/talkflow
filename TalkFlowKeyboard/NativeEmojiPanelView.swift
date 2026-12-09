import TalkFlowCore
import UIKit

/// Pure-UIKit lightweight Emoji Panel (K6.9):
/// - Uses recycled `UICollectionViewCell` with a single `UILabel` (zero pre-rendered bitmap caches for low Jetsam RAM).
/// - Categories + persisted Recents + FR/EN keyword search chips.
final class NativeEmojiPanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }

    var onSelectEmoji: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onBackspaceTap: (() -> Void)?

    private let recentsStore = EmojiRecentsStore()
    private var selectedCategory: EmojiCategory = .recents
    private var activeQuery: String = ""
    private var displayedEmojis: [String] = []
    private var forcedAppearance: KeyboardColorAppearance = .default

    private let searchStack = UIStackView()
    private let searchScrollView = UIScrollView()
    private let searchChipsStack = UIStackView()
    private let collectionView: UICollectionView
    private let bottomBar = UIStackView()
    private let abcButton = UIButton(type: .system)
    private let backspaceButton = UIButton(type: .system)
    private var categoryButtons: [EmojiCategory: UIButton] = [:]

    private static let quickSearchTerms: [(label: String, query: String)] = [
        ("Tous", ""),
        ("Rire", "rire"),
        ("Cœur", "coeur"),
        ("OK", "ok"),
        ("Merci", "merci"),
        ("Feu", "feu"),
        ("Fête", "fete"),
        ("Travail", "travail"),
        ("Café", "cafe"),
        ("Soleil", "soleil"),
    ]

    override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        setupViews()
        reloadData()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NativeEmojiPanelView, _) in
            self.applyTheme()
        }
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateAppearance(_ appearance: KeyboardColorAppearance) {
        forcedAppearance = appearance
        switch appearance {
        case .dark: overrideUserInterfaceStyle = .dark
        case .light: overrideUserInterfaceStyle = .light
        case .default: overrideUserInterfaceStyle = .unspecified
        }
        applyTheme()
    }

    func refreshRecents() {
        if selectedCategory == .recents && activeQuery.isEmpty {
            reloadData()
        }
    }

    private var effectiveIsDark: Bool {
        switch forcedAppearance {
        case .dark: return true
        case .light: return false
        case .default: return traitCollection.userInterfaceStyle == .dark
        }
    }

    private func setupViews() {
        backgroundColor = .clear

        // Top quick FR/EN keyword search strip
        searchScrollView.showsHorizontalScrollIndicator = false
        searchScrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(searchScrollView)

        searchChipsStack.axis = .horizontal
        searchChipsStack.spacing = 6
        searchChipsStack.alignment = .center
        searchChipsStack.translatesAutoresizingMaskIntoConstraints = false
        searchScrollView.addSubview(searchChipsStack)

        for (idx, item) in Self.quickSearchTerms.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = idx
            btn.setTitle(item.label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
            btn.layer.cornerRadius = 12
            btn.layer.cornerCurve = .continuous
            var cfg = UIButton.Configuration.plain()
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10)
            btn.configuration = cfg
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.activeQuery = item.query
                self.reloadData()
                self.applyTheme()
            }, for: .touchUpInside)
            searchChipsStack.addArrangedSubview(btn)
        }

        // Recycled horizontal 4-row emoji grid
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        // Bottom bar: ABC | Category icons | Backspace
        bottomBar.axis = .horizontal
        bottomBar.alignment = .center
        bottomBar.distribution = .fill
        bottomBar.spacing = 4
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomBar)

        abcButton.setTitle("ABC", for: .normal)
        abcButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        abcButton.layer.cornerRadius = 8
        abcButton.layer.cornerCurve = .continuous
        abcButton.translatesAutoresizingMaskIntoConstraints = false
        abcButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
        abcButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        abcButton.accessibilityIdentifier = "emojiABC"
        abcButton.addAction(UIAction { [weak self] _ in
            UIDevice.current.playInputClick()
            self?.onClose?()
        }, for: .touchUpInside)
        bottomBar.addArrangedSubview(abcButton)

        let catStack = UIStackView()
        catStack.axis = .horizontal
        catStack.distribution = .fillEqually
        catStack.alignment = .center
        for cat in EmojiCategory.allCases {
            let btn = UIButton(type: .system)
            btn.setImage(
                UIImage(systemName: cat.sfSymbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
                for: .normal
            )
            btn.accessibilityLabel = cat.accessibilityTitle
            btn.layer.cornerRadius = 8
            btn.layer.cornerCurve = .continuous
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.activeQuery = ""
                self.selectedCategory = cat
                self.reloadData()
                self.applyTheme()
            }, for: .touchUpInside)
            categoryButtons[cat] = btn
            catStack.addArrangedSubview(btn)
        }
        bottomBar.addArrangedSubview(catStack)

        backspaceButton.setImage(
            UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
            for: .normal
        )
        backspaceButton.layer.cornerRadius = 8
        backspaceButton.layer.cornerCurve = .continuous
        backspaceButton.translatesAutoresizingMaskIntoConstraints = false
        backspaceButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        backspaceButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        backspaceButton.accessibilityLabel = "Supprimer"
        backspaceButton.addAction(UIAction { [weak self] _ in
            UIDevice.current.playInputClick()
            self?.onBackspaceTap?()
        }, for: .touchUpInside)
        bottomBar.addArrangedSubview(backspaceButton)

        NSLayoutConstraint.activate([
            searchScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6.5),
            searchScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6.5),
            searchScrollView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            searchScrollView.heightAnchor.constraint(equalToConstant: 28),

            searchChipsStack.leadingAnchor.constraint(equalTo: searchScrollView.contentLayoutGuide.leadingAnchor),
            searchChipsStack.trailingAnchor.constraint(equalTo: searchScrollView.contentLayoutGuide.trailingAnchor),
            searchChipsStack.topAnchor.constraint(equalTo: searchScrollView.contentLayoutGuide.topAnchor),
            searchChipsStack.bottomAnchor.constraint(equalTo: searchScrollView.contentLayoutGuide.bottomAnchor),
            searchChipsStack.heightAnchor.constraint(equalTo: searchScrollView.frameLayoutGuide.heightAnchor),

            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: searchScrollView.bottomAnchor, constant: 4),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -4),

            bottomBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6.5),
            bottomBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6.5),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            bottomBar.heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    private func reloadData() {
        if !activeQuery.isEmpty {
            displayedEmojis = EmojiCatalog.search(activeQuery)
        } else {
            displayedEmojis = EmojiCatalog.emojis(for: selectedCategory, recents: recentsStore.recents)
        }
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)
    }

    private func applyTheme() {
        let isDark = effectiveIsDark
        let fg: UIColor = isDark ? .white : .black
        let pillBg = isDark ? UIColor(white: 1.0, alpha: 0.16) : UIColor(white: 1.0, alpha: 0.90)
        let activeBg = isDark ? UIColor(white: 1.0, alpha: 0.30) : UIColor.systemBlue.withAlphaComponent(0.18)

        abcButton.backgroundColor = pillBg
        abcButton.setTitleColor(fg, for: .normal)
        backspaceButton.backgroundColor = pillBg
        backspaceButton.tintColor = fg

        for (cat, btn) in categoryButtons {
            let selected = activeQuery.isEmpty && cat == selectedCategory
            btn.backgroundColor = selected ? activeBg : .clear
            btn.tintColor = selected ? fg : fg.withAlphaComponent(0.55)
        }

        for case let btn as UIButton in searchChipsStack.arrangedSubviews {
            let item = Self.quickSearchTerms[btn.tag]
            let isSelected = (item.query == activeQuery)
            btn.backgroundColor = isSelected ? activeBg : pillBg
            btn.setTitleColor(fg, for: .normal)
        }
    }

    // MARK: - UICollectionViewDataSource / Delegate

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedEmojis.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.reuseID, for: indexPath) as? EmojiCell else {
            return UICollectionViewCell()
        }
        cell.configure(emoji: displayedEmojis[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let emoji = displayedEmojis[indexPath.item]
        UIDevice.current.playInputClick()
        recentsStore.record(emoji)
        onSelectEmoji?(emoji)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let h = max(32, floor((collectionView.bounds.height - 16) / 3.0))
        return CGSize(width: 40, height: h)
    }
}

private final class EmojiCell: UICollectionViewCell {
    static let reuseID = "TalkFlowEmojiCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 27)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(emoji: String) {
        label.text = emoji
        accessibilityLabel = emoji
    }
}
