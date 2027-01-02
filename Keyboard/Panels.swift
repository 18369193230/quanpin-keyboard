import UIKit

// MARK: - Emoji panel

private final class EmojiCell: UICollectionViewCell {
    let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 30)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        label.text = nil
    }
}

final class EmojiPanelView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onPick: ((String) -> Void)?
    var onBack: (() -> Void)?
    var onDelete: (() -> Void)?

    // Static: building this per panel open allocated
    // ~1000 one-emoji Strings (Array(...).map) that were
    // freed on close, interleaved with the resident
    // keyboard/model allocations -- pure arena churn.
    // The table never changes; recents stay dynamic.
    private static let categories: [(icon: String, title: String, emojis: [String])] = [
        ("clock", "最近使用", []),
        ("face.smiling", "表情符号与人物", Array("😀😁😂🤣😊😍😘😎🤔😴😭😱🥺😤😡🙂🙃😉😌😋😛😜🤪😝🤑🤗🤭🫢🫣🤫🤔🫡🤐🤨😐😑😶🫥😏😒🙄😬🤥🫨🙂‍↔️🙂‍↕️😌😔😪🤤😴😷🤒🤕🤢🤮🤧🥵🥶🥴😵🤯🤠🥳🥸😎🤓🧐😕🫤😟🙁☹️😮😯😲😳🥺🥹😦😧😨😰😥😢😭😱😖😣😞😓😩😫🥱😤😡😠🤬😈👿💀☠️💩🤡👹👺👻👽👾🤖😺😸😹😻😼😽🙀😿😾🙈🙉🙊").map { String($0) }),
        ("pawprint", "动物与自然", Array("🐶🐱🐭🐹🐰🦊🐻🐼🐨🐯🦁🐮🐷🐸🐵🙈🙉🙊🐒🐔🐧🐦🐤🦆🦅🦉🦇🐺🐗🐴🦄🐝🪱🐛🦋🐌🐞🐜🦟🦗🕷️🦂🐢🐍🦎🦖🦕🐙🦑🦐🦞🦀🐡🐠🐟🐬🐳🐋🦈🐊🐅🐆🦓🦍🦧🐘🦛🦏🐪🐫🦒🦘🦬🐃🐂🐄🐎🐖🐏🐑🦙🐐🦌🐕🐩🦮🐕‍🦺🐈🐈‍⬛🪶🐓🦃🦤🦚🦜🦢🦩🕊️🐇🦝🦨🦡🦦🦥🐁🐀🐿️🦔🌵🎄🌲🌳🌴🪵🌱🌿☘️🍀🎍🪴🎋🍃🍂🍁🍄🐚🪨🌾💐🌷🌹🥀🌺🌸🌼🌻").map { String($0) }),
        ("fork.knife", "食物与饮料", Array("🍏🍎🍐🍊🍋🍌🍉🍇🍓🫐🍈🍒🍑🥭🍍🥥🥝🍅🍆🥑🥦🥬🥒🌶️🫑🌽🥕🫒🧄🧅🥔🍠🥐🥯🍞🥖🥨🧀🥚🍳🧈🥞🧇🥓🥩🍗🍖🦴🌭🍔🍟🍕🫓🥪🥙🧆🌮🌯🫔🥗🥘🫕🥫🍝🍜🍲🍛🍣🍱🥟🦪🍤🍙🍚🍘🍥🥠🥮🍢🍡🍧🍨🍦🥧🧁🍰🎂🍮🍭🍬🍫🍿🍩🍪🌰🥜🍯🥛🍼🫖☕🍵🧃🥤🧋🍶🍺🍻🥂🍷🥃🍸🍹🧉🍾🧊🥄🍴🍽️🥣🥡🥢🧂").map { String($0) }),
        ("soccerball", "活动", Array("⚽🏀🏈⚾🥎🎾🏐🏉🥏🎱🪀🏓🏸🏒🏑🥍🏏🪃🥅⛳🪁🏹🎣🤿🥊🥋🎽🛹🛼🛷⛸️🥌🎿⛷️🏂🪂🏋️🤼🤸⛹️🤺🤾🏌️🏇🧘🏄🏊🚣🧗🚵🚴🏆🥇🥈🥉🏅🎖️🏵️🎗️🎫🎟️🎪🤹🎭🩰🎨🎬🎤🎧🎼🎹🥁🪘🎷🎺🪗🎸🪕🎻🎲♟️🎯🎳🎮🎰🧩").map { String($0) }),
        ("car", "旅行与地点", Array("🚗🚕🚙🚌🚎🏎️🚓🚑🚒🚐🛻🚚🚛🚜🦽🦼🛴🚲🛵🏍️🛺🚨🚔🚍🚘🚖🚡🚠🚟🚃🚋🚞🚝🚄🚅🚈🚂🚆🚇🚊🚉✈️🛫🛬🛩️💺🛰️🚀🛸🚁🛶⛵🚤🛥️🛳️⛴️🚢⚓🪝⛽🚧🚦🚥🗺️🗿🗽🗼🏰🏯🏟️🎡🎢🎠⛲⛱️🏖️🏝️🏜️🌋⛰️🏔️🗻🏕️⛺🏠🏡🏘️🏚️🏗️🏭🏢🏬🏣🏤🏥🏦🏨🏪🏫🏩💒🏛️⛪🕌🕍🛕🕋⛩️").map { String($0) }),
        ("lightbulb", "物品", Array("⌚📱📲💻⌨️🖥️🖨️🖱️🖲️🕹️🗜️💽💾💿📀📼📷📸📹🎥📽️🎞️📞☎️📟📠📺📻🎙️🎚️🎛️🧭⏱️⏲️⏰🕰️⌛⏳📡🔋🪫🔌💡🔦🕯️🪔🧯🛢️💸💵💴💶💷🪙💰💳💎⚖️🪜🧰🔧🔨⚒️🛠️⛏️🪚🔩⚙️🪤🧱⛓️🧲🔫💣🧨🪓🔪🗡️⚔️🛡️🚬⚰️🪦⚱️🏺🔮📿🧿💈⚗️🔭🔬🕳️🩹🩺💊💉🩸🧬🦠🧫🧪🌡️🧹🪠🧺🧻🚽🚰🚿🛁🛀🧼🪥🪒🧽🧴🛎️🔑🗝️🚪🪑🛋️🛏️🛌🧸🪆🖼️🪞🪟🛍️🛒🎁🎈🎏🎀🪄🪅🎊🎉🎎🏮🎐🧧✉️📩📨📧💌📥📤📦🏷️🪧📪📫📬📭📮📯📜📃📄📑🧾📊📈📉🗒️🗓️📆📅🗑️📇🗃️🗳️🗄️📋📁📂🗂️🗞️📰📓📔📒📕📗📘📙📚📖🔖🧷🔗📎🖇️📐📏🧮📌📍✂️🖊️🖋️✒️🖌️🖍️📝✏️🔍🔎🔏🔐🔒🔓").map { String($0) }),
        ("flag", "旗帜", Array("🏁🚩🎌🏴🏳️🏳️‍🌈🏳️‍⚧️🏴‍☠️🇨🇳🇭🇰🇲🇴🇹🇼🇯🇵🇰🇷🇺🇸🇬🇧🇫🇷🇩🇪🇮🇹🇪🇸🇵🇹🇷🇺🇨🇦🇦🇺🇳🇿🇮🇳🇧🇷🇲🇽🇦🇷🇨🇱🇵🇪🇨🇴🇻🇪🇿🇦🇪🇬🇳🇬🇰🇪🇲🇦🇹🇷🇸🇦🇦🇪🇮🇱🇮🇷🇮🇶🇵🇰🇧🇩🇹🇭🇻🇳🇮🇩🇲🇾🇸🇬🇵🇭🇲🇲🇰🇭🇱🇦🇳🇵🇱🇰🇦🇫🇰🇿🇺🇿🇲🇳🇨🇭🇦🇹🇧🇪🇳🇱🇱🇺🇮🇪🇩🇰🇳🇴🇸🇪🇫🇮🇮🇸🇵🇱🇨🇿🇸🇰🇭🇺🇷🇴🇧🇬🇬🇷🇭🇷🇷🇸🇺🇦🇧🇾🇱🇹🇱🇻🇪🇪").map { String($0) })
    ]

    private var selectedCategory = 1
    private var recents: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recent_emojis") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "recent_emojis") }
    }
    private var currentEmojis: [String] {
        selectedCategory == 0 ? recents : Self.categories[selectedCategory].emojis
    }

    private let titleLabel = UILabel()
    private var collectionView: UICollectionView!
    private var categoryButtons: [UIButton] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        PerfLog.livePanelViews += 1

        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .secondaryLabel
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(EmojiCell.self, forCellWithReuseIdentifier: "emoji")
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        // Bottom category bar, WeChat style: green back, categories, delete.
        let back = UIButton(type: .system)
        back.setImage(UIImage(systemName: "arrow.left"), for: .normal)
        back.tintColor = .white
        back.backgroundColor = .systemGreen
        back.layer.cornerRadius = 10
        back.addAction(UIAction { [weak self] _ in self?.onBack?() },
                       for: .touchUpInside)
        back.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let delete = UIButton(type: .system)
        delete.setImage(UIImage(systemName: "delete.left"), for: .normal)
        delete.tintColor = .secondaryLabel
        // 1% fill: transparent frames pass touches through
        // in the extension (see clearAssocButton).
        delete.backgroundColor = UIColor(white: 0, alpha: 0.01)
        delete.addAction(UIAction { [weak self] _ in self?.onDelete?() },
                         for: .touchUpInside)
        delete.widthAnchor.constraint(equalToConstant: 52).isActive = true

        var barViews: [UIView] = [back]
        for (index, category) in Self.categories.enumerated() {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: category.icon), for: .normal)
            button.tag = index
            button.addAction(UIAction { [weak self] _ in
                self?.selectCategory(index)
            }, for: .touchUpInside)
            categoryButtons.append(button)
            barViews.append(button)
        }
        barViews.append(delete)
        let bar = UIStackView(arrangedSubviews: barViews)
        bar.axis = .horizontal
        bar.distribution = .fillEqually
        bar.spacing = 4
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.heightAnchor.constraint(equalToConstant: 22),
            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            collectionView.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -4),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            bar.heightAnchor.constraint(equalToConstant: 28)
        ])
        selectCategory(1)
    }

    deinit { PerfLog.livePanelViews -= 1 }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func selectCategory(_ index: Int) {
        selectedCategory = index
        titleLabel.text = Self.categories[index].title
        for (i, button) in categoryButtons.enumerated() {
            button.tintColor = i == index ? .label : .tertiaryLabel
            button.backgroundColor = i == index
                ? UIColor(white: 1, alpha: 0.12)
                : UIColor(white: 0, alpha: 0.01)
            button.layer.cornerRadius = 17
        }
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        currentEmojis.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = (collectionView.bounds.width - 16 - 16) / 9
        return CGSize(width: width, height: width)
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        // Reused cell with a persistent label: the old
        // dequeue-then-rebuild created a UILabel (plus
        // backing store) for every cell on every scroll
        // pass and category switch.
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: "emoji",
            for: indexPath) as! EmojiCell
        cell.label.text = currentEmojis[indexPath.item]
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let emoji = currentEmojis[indexPath.item]
        var list = recents.filter { $0 != emoji }
        list.insert(emoji, at: 0)
        recents = Array(list.prefix(36))
        onPick?(emoji)
    }
}

/// One reusable chip in the word picker. Highlight is a
/// background swap only; reuse resets it so a recycled cell
/// never shows a stale selection.
private final class WordPickerCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 17)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        contentView.layer.cornerRadius = 6
        contentView.clipsToBounds = true
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.text = nil
        setHighlighted(false)
    }

    func configure(text: String, highlighted: Bool) {
        label.text = text
        setHighlighted(highlighted)
    }

    func setHighlighted(_ highlighted: Bool) {
        contentView.backgroundColor = highlighted
            ? UIColor.systemGreen.withAlphaComponent(0.35)
            : .clear
    }
}

/// One reusable clipboard card. The subtree (peek stack,
/// action buttons, card, label, more button, pan) is
/// built once; configure() only swaps text, visibility
/// and callbacks. The old cellForRow dequeued a bare
/// cell and rebuilt ~10 views + ~15 constraints + 3
/// buttons with fresh UIAction closures for every row
/// on every scroll pass -- allocation churn interleaved
/// with resident allocations, i.e. arena fragmentation.
/// Visible layout, tags (98 closed / 99 revealed, read
/// by didSelectRow) and the pan contract are unchanged.
private final class ClipboardCell: UITableViewCell {
    var onAction: ((Int) -> Void)?
    var onMore: (() -> Void)?
    let cardPan = UIPanGestureRecognizer()

    private let peekOuter = UIView()
    private let peekInner = UIView()
    private let actions = UIStackView()
    private let card = UIView()
    private let label = UILabel()
    private let more = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style,
                   reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        for (peek, offset) in [(peekOuter, CGFloat(10)),
                               (peekInner, CGFloat(5))] {
            peek.backgroundColor = UIColor {
                $0.userInterfaceStyle == .dark
                    ? UIColor(white: 1, alpha: 0.10)
                    : UIColor(white: 1, alpha: 0.45) }
            peek.layer.cornerRadius = 14
            peek.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(peek)
            NSLayoutConstraint.activate([
                peek.topAnchor.constraint(
                    equalTo: contentView.topAnchor,
                    constant: 4 + offset),
                peek.bottomAnchor.constraint(
                    equalTo: contentView.bottomAnchor,
                    constant: -4 + offset),
                peek.leadingAnchor.constraint(
                    equalTo: contentView.leadingAnchor,
                    constant: 12 + offset),
                peek.trailingAnchor.constraint(
                    equalTo: contentView.trailingAnchor,
                    constant: -12 - offset)
            ])
        }
        // Action buttons behind the card; tapping the
        // more button slides the card left to reveal
        // them, same look as swiping left.
        actions.axis = .horizontal
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        let specs: [(String, UIColor)] = [
            ("+ 常用语", .systemGray4),
            ("选词", .systemGray4),
            ("删除", .systemRed)
        ]
        for (index, spec) in specs.enumerated() {
            let button = UIButton(type: .system)
            button.setTitle(spec.0, for: .normal)
            button.setTitleColor(
                spec.0 == "删除" ? .white : .label,
                for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 15)
            button.backgroundColor = spec.1
            button.layer.cornerRadius = 14
            button.widthAnchor.constraint(
                equalToConstant: 68).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.onAction?(index)
            }, for: .touchUpInside)
            actions.addArrangedSubview(button)
        }
        contentView.addSubview(actions)
        NSLayoutConstraint.activate([
            actions.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: 6),
            actions.bottomAnchor.constraint(
                equalTo: contentView.bottomAnchor, constant: -6),
            actions.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -16)
        ])
        card.tag = 98
        card.backgroundColor = UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(white: 0.22, alpha: 1)
                : UIColor(white: 0.92, alpha: 1) }
        card.layer.cornerRadius = 16
        card.layer.borderWidth = 0.5
        card.layer.borderColor =
            UIColor(white: 1, alpha: 0.18).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)
        cardPan.addTarget(self, action: #selector(cardPanned(_:)))
        cardPan.cancelsTouchesInView = true
        card.addGestureRecognizer(cardPan)
        label.font = .systemFont(ofSize: 16)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)
        more.setImage(UIImage(systemName: "ellipsis"),
                      for: .normal)
        more.tintColor = .secondaryLabel
        more.transform = CGAffineTransform(rotationAngle: .pi / 2)
        more.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(more)
        // One persistent action; in phrases mode the
        // menu is the primary action and onMore is nil,
        // so this cannot fire a stale handler.
        more.addAction(UIAction { [weak self] _ in
            self?.onMore?()
        }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: 4),
            card.bottomAnchor.constraint(
                equalTo: contentView.bottomAnchor, constant: -4),
            card.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -12),
            label.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(
                equalTo: card.centerYAnchor),
            label.trailingAnchor.constraint(
                equalTo: more.leadingAnchor, constant: -4),
            // Hit area fills the card's full height and
            // right edge; the glyph stays centered in it.
            more.trailingAnchor.constraint(
                equalTo: card.trailingAnchor),
            more.topAnchor.constraint(equalTo: card.topAnchor),
            more.bottomAnchor.constraint(
                equalTo: card.bottomAnchor),
            more.widthAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onAction = nil
        onMore = nil
        label.text = nil
        more.menu = nil
        card.tag = 98
        card.transform = .identity
    }

    func configure(text: String, folded: Bool,
                   showingPhrases: Bool, menu: UIMenu?) {
        // Preview only: handing UILabel a multi-KB log
        // makes CoreText lay out the whole string for a
        // one-line truncated label, per visible cell.
        // The full text is untouched in the store and
        // onPick inserts it.
        label.text = String(text.prefix(120))
            .replacingOccurrences(of: "\n", with: " ")
        peekOuter.isHidden = !folded
        peekInner.isHidden = !folded
        actions.isHidden = showingPhrases || folded
        cardPan.isEnabled = !showingPhrases
        card.tag = 98
        card.transform = .identity
        more.menu = menu
        more.showsMenuAsPrimaryAction = showingPhrases
    }

    func closeCard() {
        guard card.tag == 99 else { return }
        card.tag = 98
        UIView.animate(withDuration: 0.25) {
            self.card.transform = .identity
        }
    }

    func toggleCard() {
        let revealed = card.transform.tx != 0
        card.tag = revealed ? 98 : 99
        UIView.animate(withDuration: 0.25) {
            self.card.transform = revealed
                ? .identity
                : CGAffineTransform(translationX: -228, y: 0)
        }
    }

    // Swipe-left on a card: +常用语 / 选词 / 删除.
    // The horizontal-only gate lives in the panel's
    // gestureRecognizerShouldBegin (delegate), as before.
    @objc private func cardPanned(
        _ gesture: UIPanGestureRecognizer) {
        let t = gesture.translation(in: card)
        switch gesture.state {
        case .changed:
            if abs(t.y) > abs(t.x) + 10 { return }
            let base: CGFloat = card.tag == 99 ? -228 : 0
            let x = min(0, max(-228, base + t.x))
            card.transform =
                CGAffineTransform(translationX: x, y: 0)
        case .ended, .cancelled:
            let open = card.transform.tx < -80
            card.tag = open ? 99 : 98
            UIView.animate(withDuration: 0.25) {
                self.card.transform = open
                    ? CGAffineTransform(
                        translationX: -228, y: 0)
                    : .identity
            }
        default:
            break
        }
    }
}

/// Reusable section header (昨天 / 以下为 N 天前）:
/// viewForHeaderInSection used to build a container,
/// label, two rules and their constraints fresh on
/// every display.
private final class ClipboardHeaderView:
    UITableViewHeaderFooterView {
    private let label = UILabel()
    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        backgroundView = UIView()
        backgroundView?.backgroundColor = .clear
        contentView.backgroundColor = .clear
        label.font = .systemFont(ofSize: 12)
        label.textColor = .tertiaryLabel
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        for side in [0, 1] {
            let line = UIView()
            line.backgroundColor = UIColor.separator
            line.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(line)
            NSLayoutConstraint.activate([
                line.centerYAnchor.constraint(
                    equalTo: contentView.centerYAnchor),
                line.heightAnchor.constraint(
                    equalToConstant: 0.5),
                side == 0
                    ? line.leadingAnchor.constraint(
                        equalTo: contentView.leadingAnchor,
                        constant: 40)
                    : line.trailingAnchor.constraint(
                        equalTo: contentView.trailingAnchor,
                        constant: -40),
                side == 0
                    ? line.trailingAnchor.constraint(
                        equalTo: label.leadingAnchor,
                        constant: -10)
                    : line.leadingAnchor.constraint(
                        equalTo: label.trailingAnchor,
                        constant: 10)
            ])
        }
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(
                equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(
                equalTo: contentView.centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    func configure(title: String) { label.text = title }
}

// MARK: - Clipboard panel

final class ClipboardPanelView: UIView, UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onPick: ((String) -> Void)?
    var onPickWord: ((String) -> Void)?
    var onBack: (() -> Void)?

    private let tableView = UITableView()
    private let emptyLabel = UILabel()
    private let segmented = UISegmentedControl(items: ["剪贴板", "常用语"])
    var hasFullAccess = false
    private var phrases: [String] {
        get { UserDefaults.standard.stringArray(forKey: "common_phrases") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "common_phrases") }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        PerfLog.livePanelViews += 1

        let backButton = UIButton(type: .system)
        backButton.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        backButton.tintColor = KeyStyle.keyColor ?? .label
        backButton.backgroundColor = .systemGray5
        backButton.layer.cornerRadius = 19
        backButton.addAction(UIAction { [weak self] _ in self?.onBack?() },
                             for: .touchUpInside)

        segmented.selectedSegmentIndex = 0
        segmented.addTarget(self, action: #selector(segmentChanged),
                            for: .valueChanged)

        let moreButton = UIButton(type: .system)
        moreButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        moreButton.tintColor = KeyStyle.keyColor ?? .label
        moreButton.backgroundColor = .systemGray5
        moreButton.layer.cornerRadius = 19
        moreButton.menu = UIMenu(children: [
            UIAction(title: "清空剪贴板", image: UIImage(systemName: "trash"),
                     attributes: .destructive) { [weak self] _ in
                ClipboardStore.shared.clear()
                self?.reload()
            }
        ])
        moreButton.showsMenuAsPrimaryAction = true

        let headerSpacer1 = UIView()
        let headerSpacer2 = UIView()
        let header = UIStackView(arrangedSubviews: [
            backButton, headerSpacer1, segmented, headerSpacer2, moreButton])
        header.axis = .horizontal
        header.spacing = 12
        header.alignment = .center
        backButton.widthAnchor.constraint(equalToConstant: 38).isActive = true
        backButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        moreButton.widthAnchor.constraint(equalToConstant: 38).isActive = true
        moreButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        segmented.widthAnchor.constraint(equalToConstant: 230).isActive = true
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ClipboardCell.self,
                           forCellReuseIdentifier: "clip")
        tableView.register(ClipboardHeaderView.self,
                           forHeaderFooterViewReuseIdentifier: "clipHeader")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)

        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 42),
            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 16),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        ])
    }

    deinit { PerfLog.livePanelViews -= 1 }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func segmentChanged() { reload() }
    private var showingPhrases: Bool { segmented.selectedSegmentIndex == 1 }
    private var earlierExpanded = false

    // nil until the first reload runs, so a panel that opens on an
    // empty list still gets its empty-state label configured.
    private var lastSignature: String?
    func reload() {
        // The 1.5s capture timer calls this constantly; reloading
        // unconditionally recreated cells and snapped swiped cards
        // shut. Only reload when content actually changed.
        // The history carries a modification counter, so the 1.5s
        // timer no longer concatenates every item's text to find out
        // whether anything changed.
        // The signature always carries its segment (and, for the
        // clipboard, the full-access flag the empty text depends
        // on), so switching between two empty lists — or granting
        // full access — still refreshes the empty-state label.
        let signature: String
        if showingPhrases {
            let list = phrases
            signature = "p\(list.count)-\(list.first?.hashValue ?? 0)"
                + "-\(list.last?.hashValue ?? 0)"
        } else if ClipboardStore.shared.items.isEmpty {
            signature = hasFullAccess ? "c-empty" : "c-noaccess"
        } else {
            signature = "c\(ClipboardStore.shared.revision)"
        }
        guard signature != lastSignature else { return }
        lastSignature = signature
        tableView.reloadData()
        let empty = showingPhrases ? phrases.isEmpty
            : ClipboardStore.shared.items.isEmpty
        tableView.isHidden = empty
        emptyLabel.isHidden = !empty
        emptyLabel.text = showingPhrases
            ? "暂无常用语\n在剪贴板条目右侧菜单里可存为常用语"
            : (hasFullAccess
                ? "暂无剪贴板历史\n复制内容后打开键盘会自动收进来"
                : "需要开启「完全访问」才能读取剪贴板\n设置 → 通用 → 键盘 → 键盘 → 自然双拼")
    }

    // Sections by day, WeChat style.
    //
    // The today/yesterday/earlier split walks the whole history and
    // asks Calendar about every item, and the table's data source reads
    // sections several times per cell. Compute the split once per
    // (history revision, calendar day) and reuse it; the "N days ago"
    // title is still evaluated on every read, as before.
    // Index arrays into ClipboardStore.items, not copies of
    // the items themselves: the strings are shared either
    // way, but 5000 structs + three array buffers per panel
    // open is pointless churn in a memory-capped extension.
    private var groupsCache: (today: [Int],
                              yesterday: [Int],
                              earlier: [Int]) = ([], [], [])
    private var groupsCacheRevision = -1
    private var groupsCacheDayStart = Date.distantFuture
    private var groupsCacheDayEnd = Date.distantPast

    private var sectionGroups: (today: [Int],
                                yesterday: [Int],
                                earlier: [Int]) {
        let now = Date()
        let revision = ClipboardStore.shared.revision
        if revision == groupsCacheRevision,
           now >= groupsCacheDayStart, now < groupsCacheDayEnd {
            return groupsCache
        }
        let calendar = Calendar.current
        var today: [Int] = []
        var yesterday: [Int] = []
        var earlier: [Int] = []
        for (index, item) in ClipboardStore.shared.items.enumerated() {
            if calendar.isDateInToday(item.date) { today.append(index) }
            else if calendar.isDateInYesterday(item.date) {
                yesterday.append(index)
            } else { earlier.append(index) }
        }
        groupsCache = (today, yesterday, earlier)
        groupsCacheRevision = revision
        if let day = calendar.dateInterval(of: .day, for: now) {
            groupsCacheDayStart = day.start
            groupsCacheDayEnd = day.end
        } else {
            // No usable day window: never reuse.
            groupsCacheDayStart = .distantFuture
            groupsCacheDayEnd = .distantPast
        }
        return groupsCache
    }

    private var sections: [(title: String, indices: [Int])] {
        let calendar = Calendar.current
        let groups = sectionGroups
        var result: [(String, [Int])] = []
        if !groups.today.isEmpty { result.append(("今天", groups.today)) }
        if !groups.yesterday.isEmpty {
            result.append(("昨天", groups.yesterday))
        }
        if !groups.earlier.isEmpty {
            let firstEarlier = ClipboardStore.shared
                .items[groups.earlier[0]]
            let days = max(1, calendar.dateComponents(
                [.day], from: firstEarlier.date, to: Date()).day ?? 1)
            result.append(("以下为 \(days) 天前的内容", groups.earlier))
        }
        return result
    }

    private func itemText(section: Int, row: Int) -> String {
        let index = sections[section].indices[row]
        return ClipboardStore.shared.items[index].text
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        showingPhrases ? 1 : sections.count
    }

    func tableView(_ tableView: UITableView,
                   numberOfRowsInSection section: Int) -> Int {
        if showingPhrases { return phrases.count }
        // Older-than-yesterday items stay folded into a stack until tapped.
        if section == sections.count - 1,
           sections[section].title.hasPrefix("以下为"),
           !earlierExpanded {
            return 1
        }
        return sections[section].indices.count
    }

    private func isFoldedStack(_ indexPath: IndexPath) -> Bool {
        !showingPhrases && !earlierExpanded
            && indexPath.section == sections.count - 1
            && sections[indexPath.section].title.hasPrefix("以下为")
            && sections[indexPath.section].indices.count > 1
    }

    func tableView(_ tableView: UITableView,
                   viewForHeaderInSection section: Int) -> UIView? {
        guard !showingPhrases else { return nil }
        if sections[section].title == "今天" { return nil }
        let header = tableView.dequeueReusableHeaderFooterView(
            withIdentifier: "clipHeader") as! ClipboardHeaderView
        header.configure(title: sections[section].title)
        return header
    }

    func tableView(_ tableView: UITableView,
                   heightForHeaderInSection section: Int) -> CGFloat {
        if showingPhrases { return 0 }
        return sections[section].title == "今天" ? 6 : 30
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        50
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "clip",
            for: indexPath) as! ClipboardCell
        let text = showingPhrases ? phrases[indexPath.row]
            : itemText(section: indexPath.section,
                       row: indexPath.row)
        // The pan delegate (horizontal-only gate) is the
        // panel; assigning it per configure is idempotent.
        cell.cardPan.delegate = self
        if showingPhrases {
            cell.onAction = nil
            cell.onMore = nil
            cell.configure(
                text: text, folded: false,
                showingPhrases: true,
                menu: UIMenu(children: [
                    UIAction(title: "删除",
                             image: UIImage(
                                systemName: "trash"),
                             attributes: .destructive) {
                        [weak self] _ in
                        guard let self else { return }
                        var list = self.phrases
                        list.removeAll { $0 == text }
                        self.phrases = list
                        self.reload()
                    }
                ]))
        } else {
            cell.onAction = { [weak self, weak cell] index in
                guard let self else { return }
                switch index {
                case 0:
                    cell?.closeCard()
                    guard !self.phrases.contains(text)
                    else { return }
                    self.phrases = [text] + self.phrases
                    self.reload()
                case 1:
                    cell?.closeCard()
                    self.showWordPicker(text)
                default:
                    if let found = ClipboardStore.shared.items
                        .firstIndex(where: { $0.text == text }) {
                        ClipboardStore.shared.remove(at: found)
                    }
                    self.reload()
                }
            }
            cell.onMore = { [weak cell] in cell?.toggleCard() }
            cell.configure(text: text,
                           folded: isFoldedStack(indexPath),
                           showingPhrases: false, menu: nil)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isFoldedStack(indexPath) {
            earlierExpanded = true
            tableView.reloadData()
            return
        }
        if let card = tableView.cellForRow(at: indexPath)?
            .contentView.viewWithTag(99), card.transform.tx != 0 {
            card.tag = 98
            UIView.animate(withDuration: 0.25) { card.transform = .identity }
            return
        }
        let text = showingPhrases ? phrases[indexPath.row]
            : itemText(section: indexPath.section,
                       row: indexPath.row)
        onPick?(text)
    }
    // Swipe-left on a card: +常用语 / 选词 / 删除, WeChat style.
    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        return nil // custom card pan handles swipe-left
    }

    // 滑动选词: tokens as chips; drag across them, release to insert.
    //
    // Chips live in a UICollectionView with cell reuse: the
    // old build created one UILabel per token up front, so a
    // several-thousand-character entry materialized thousands
    // of labels (each with its own backing store) and could
    // jetsam the extension on open. Reuse keeps only the
    // visible chips alive; the token list itself (and the
    // measured widths) is all that scales with text length,
    // and no token-count limit is imposed.
    private func showWordPicker(_ text: String) {
        let tokens = Self.tokenize(text)
        guard !tokens.isEmpty else { return }
        let overlay = UIView()
        overlay.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.08, alpha: 1) : UIColor(white: 0.96, alpha: 1) }
        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlay)

        let back = UIButton(type: .system)
        back.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        back.tintColor = KeyStyle.keyColor ?? .label
        back.backgroundColor = .systemGray5
        back.layer.cornerRadius = 19
        back.translatesAutoresizingMaskIntoConstraints = false
        // Weak capture: a strong one cycles
        // overlay -> back button -> action -> overlay and
        // leaks the whole picker on every open.
        back.addAction(UIAction { [weak self, weak overlay] _ in
            overlay?.removeFromSuperview()
            self?.clearWordPicker()
        }, for: .touchUpInside)
        overlay.addSubview(back)

        let title = UILabel()
        title.text = "滑动选词"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(title)

        let card = UIView()
        card.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 1, alpha: 0.7) }
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(card)

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        layout.sectionInset = UIEdgeInsets(
            top: 10, left: 10, bottom: 10, right: 10)
        let collection = UICollectionView(
            frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.dataSource = self
        collection.delegate = self
        collection.register(WordPickerCell.self,
                            forCellWithReuseIdentifier: "wordChip")
        collection.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(collection)

        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            back.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 6),
            back.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 14),
            back.widthAnchor.constraint(equalToConstant: 38),
            back.heightAnchor.constraint(equalToConstant: 38),
            title.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            card.topAnchor.constraint(equalTo: back.bottomAnchor, constant: 12),
            card.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -12),
            card.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -12),
            collection.topAnchor.constraint(equalTo: card.topAnchor),
            collection.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: card.trailingAnchor)
        ])

        // Measured once per open; a width per token is 8
        // bytes, versus a label + backing store per token.
        let font = UIFont.systemFont(ofSize: 17)
        pickerTokens = tokens
        pickerWidths = tokens.map {
            ceil(($0 as NSString).size(
                withAttributes: [.font: font]).width) + 10
        }
        pickerCollection = collection
        pickerStart = nil
        pickerEnd = nil
        collection.reloadData()
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(wordPickerPan(_:)))
        // No delegate: the card-pan delegate below gates
        // pans to horizontal-only, which would break
        // selection drags that start vertically. The old
        // overlay pan had no delegate either; it competes
        // with the collection's scroll pan the same way it
        // competed with the old scroll view's.
        overlay.addGestureRecognizer(pan)
    }

    private func clearWordPicker() {
        pickerCollection = nil
        pickerTokens = []
        pickerWidths = []
        pickerStart = nil
        pickerEnd = nil
    }

    private weak var pickerCollection: UICollectionView?
    private var pickerTokens: [String] = []
    private var pickerWidths: [CGFloat] = []
    private var pickerStart: Int?
    private var pickerEnd: Int?

    private var pickerRange: ClosedRange<Int>? {
        guard let s = pickerStart, let e = pickerEnd else {
            return nil
        }
        return min(s, e)...max(s, e)
    }

    func collectionView(_ collectionView: UICollectionView,
                        numberOfItemsInSection section: Int) -> Int {
        pickerTokens.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let maxWidth = collectionView.bounds.width - 20
        let width = indexPath.item < pickerWidths.count
            ? pickerWidths[indexPath.item] : 44
        return CGSize(width: min(width, max(44, maxWidth)),
                      height: 34)
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: "wordChip",
            for: indexPath) as! WordPickerCell
        cell.configure(
            text: pickerTokens[indexPath.item],
            highlighted: pickerRange?.contains(indexPath.item)
                ?? false)
        return cell
    }

    private func refreshPickerHighlight() {
        guard let collection = pickerCollection else { return }
        for cell in collection.visibleCells {
            guard let indexPath = collection.indexPath(for: cell),
                  let chip = cell as? WordPickerCell else {
                continue
            }
            chip.setHighlighted(
                pickerRange?.contains(indexPath.item) ?? false)
        }
    }

    @objc private func wordPickerPan(_ pan: UIPanGestureRecognizer) {
        guard let collection = pickerCollection else { return }
        let point = pan.location(in: collection)
        func indexAt() -> Int? {
            // Nearest chip within a small tolerance, as the
            // old frame hit-test inset chips by (-2, -3).
            if let indexPath = collection.indexPathForItem(at: point) {
                return indexPath.item
            }
            var best: (item: Int, distance: CGFloat)?
            for cell in collection.visibleCells {
                let frame = cell.frame.insetBy(dx: -2, dy: -3)
                guard frame.contains(point),
                      let indexPath = collection.indexPath(for: cell)
                else { continue }
                let dx = point.x - frame.midX
                let dy = point.y - frame.midY
                let distance = dx * dx + dy * dy
                if best == nil || distance < best!.distance {
                    best = (indexPath.item, distance)
                }
            }
            return best?.item
        }
        switch pan.state {
        case .began:
            pickerStart = indexAt()
            pickerEnd = pickerStart
            refreshPickerHighlight()
        case .changed:
            if let i = indexAt() { pickerEnd = i }
            refreshPickerHighlight()
        case .ended, .cancelled:
            if let range = pickerRange {
                let picked = pickerTokens[range].joined()
                onPickWord?(picked)
            }
        default:
            break
        }
    }

    private static func tokenize(_ text: String) -> [String] {
        // Word-boundary tokens that reassemble into the original text.
        let ns = text as NSString
        let tokenizer = CFStringTokenizerCreate(
            nil, text as CFString, CFRange(location: 0, length: ns.length),
            kCFStringTokenizerUnitWordBoundary, nil)
        var tokens: [String] = []
        var last = 0
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if range.location > last {
                tokens.append(ns.substring(
                    with: NSRange(location: last,
                                  length: range.location - last)))
            }
            tokens.append(ns.substring(
                with: NSRange(location: range.location, length: range.length)))
            last = range.location + range.length
        }
        if last < ns.length {
            tokens.append(ns.substring(from: last))
        }
        return tokens.filter { !$0.isEmpty }
    }
}

// MARK: - Settings panel
//
// Only keyboard height, haptics and key sound remain here;
// every other
// setting moved to the host app (shared via App Group).

final class SettingsPanelView: UIView {
    var onIntensityChanged: ((Double) -> Void)?
    var onIntensityCommitted: ((Double) -> Void)?
    var onCopyPerfLog: (() -> Void)?
    var onHeightChanged: ((Double) -> Void)?

    private let slider = UISlider()
    private let valueLabel = UILabel()

    init(intensity: Double, hasFullAccess: Bool) {
        super.init(frame: .zero)
        PerfLog.livePanelViews += 1

        let heightTitle = UILabel()
        heightTitle.text = "键盘高度"
        heightTitle.font = .systemFont(ofSize: 16, weight: .medium)
        // Percent of the default height (302pt
        // = 100%), same read as the volume %.
        let heightValue = UILabel()
        heightValue.font = .systemFont(ofSize: 15)
        heightValue.textColor = .secondaryLabel
        heightValue.textAlignment = .right
        func heightLabel(_ value: Float) {
            heightValue.text =
                "\(Int((Double(value) / 302 * 100).rounded()))%"
        }
        let heightRow = UIStackView(
            arrangedSubviews: [heightTitle, heightValue])
        heightRow.axis = .horizontal
        let heightSlider = UISlider()
        heightSlider.minimumValue = 260
        heightSlider.maximumValue = 360
        let savedHeight = Settings.keyboardHeight
        heightSlider.value = Float(savedHeight > 0 ? savedHeight : 302)
        heightLabel(heightSlider.value)
        heightSlider.addAction(UIAction { [weak self] action in
            guard let slider = action.sender as? UISlider else { return }
            heightLabel(slider.value)
            self?.onHeightChanged?(Double(slider.value))
        }, for: .valueChanged)
        heightSlider.addAction(UIAction { action in
            guard let slider = action.sender as? UISlider else { return }
            Settings.keyboardHeight = Double(slider.value)
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let title = UILabel()
        title.text = "震动强度"
        title.font = .systemFont(ofSize: 16, weight: .medium)
        valueLabel.font = .systemFont(ofSize: 15)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        let titleRow = UIStackView(arrangedSubviews: [title, valueLabel])
        titleRow.axis = .horizontal
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.value = Float(intensity)
        slider.addTarget(self, action: #selector(sliderChanged),
                         for: .valueChanged)
        // Persist only when the drag ends (same as the height
        // slider): writing the shared suite on every
        // valueChanged tick re-serializes the whole suite
        // plist -- bigram table included -- dozens of times
        // per drag, and the malloc arena keeps the peak.
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onIntensityCommitted?(Double(self.slider.value))
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let soundTitle = UILabel()
        soundTitle.text = "按键声音"
        soundTitle.font = .systemFont(ofSize: 16, weight: .medium)
        // Tap cycles the independent sound
        // choice; the label names the current
        // one so no picker row is needed here.
        let soundButton = UIButton(type: .system)
        func soundLabel() -> String {
            switch Settings.keySoundChoice {
            case "typeball": return "球头咔哒"
            case "typewriter": return "打字机敲击"
            case "bell": return "圣诞铃铛"
            case "off": return "关闭"
            default: return "跟随主题"
            }
        }
        soundButton.setTitle(
            soundLabel(), for: .normal)
        soundButton.titleLabel?.font =
            .systemFont(ofSize: 16)
        soundButton.addAction(UIAction { _ in
            let choices = Settings.keySoundChoices
            let next = choices[
                ((choices.firstIndex(
                    of: Settings.keySoundChoice)
                    ?? 0) + 1) % choices.count]
            Settings.keySoundChoice = next
            soundButton.setTitle(
                soundLabel(), for: .normal)
        }, for: .touchUpInside)
        let soundRow = UIStackView(
            arrangedSubviews: [soundTitle, soundButton])
        soundRow.axis = .horizontal
        soundRow.alignment = .center
        let volumeTitle = UILabel()
        volumeTitle.text = "按键音量"
        volumeTitle.font =
            .systemFont(ofSize: 16, weight: .medium)
        let volumeSlider = UISlider()
        volumeSlider.minimumValue = 0
        volumeSlider.maximumValue = 1
        volumeSlider.value =
            Float(Settings.keySoundVolume)
        // Persist + preview on release, like the
        // haptic slider (no suite write per tick).
        volumeSlider.addAction(UIAction { action in
            guard let slider = action.sender as? UISlider
            else { return }
            Settings.keySoundVolume =
                Double(slider.value)
            ThemeSound.play(
                spec: ThemeSoundSpec.resolved(
                    choice: Settings.keySoundChoice,
                    theme: KeyStyle.palette?.sound,
                    volumeScale:
                        Settings.keySoundVolume))
        }, for: [.touchUpInside, .touchUpOutside,
                 .touchCancel])
        let volumeRow = UIStackView(
            arrangedSubviews: [volumeTitle,
                               volumeSlider])
        volumeRow.axis = .horizontal
        volumeRow.alignment = .center
        volumeRow.spacing = 12

        let hint = UILabel()
        hint.text = "更新词库、云端/本地大模型、云端候选、落叶等设置在「自然双拼」App 里"
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0

        let perfButton = UIButton(type: .system)
        perfButton.setTitle("复制性能日志", for: .normal)
        perfButton.titleLabel?.font = .systemFont(ofSize: 14)
        perfButton.contentHorizontalAlignment = .left
        perfButton.addAction(UIAction { [weak self] _ in
            self?.onCopyPerfLog?()
            PerfLog.cacheLine = Engine.shared.cacheStats()
                + LibimeBridge.shared.cacheStats()
            PerfLog.engineLine =
                LibimeBridge.shared.engineLine
            let summary = PerfLog.summary()
            // Post-copy allocated stamp (see
            // onCopyPerfLog): if the arena step is
            // already here, it is the copy transient,
            // not the panel return rebuild. The stamp
            // rides in the copied text itself, taken
            // after summary() built the log string
            // (the large transient; the pasteboard
            // write of the finished string is small).
            // Exactly one pasteboard write: writing
            // summary first and summary+stamp second
            // put two near-identical logs into
            // clipboard history per click.
            let stamp = String(
                format: " afterCopy allocated=%.1f",
                PerfLog.mallocAllocatedMB())
            PerfLog.diagnoseLine += stamp
            UIPasteboard.general.string =
                summary + "\ndiagnose:" + stamp
        }, for: .touchUpInside)

        func group(_ name: String, _ views: [UIView]) -> UIStackView {
            let header = UILabel()
            header.text = name
            header.font = .systemFont(ofSize: 13, weight: .semibold)
            header.textColor = .secondaryLabel
            let body = UIStackView(arrangedSubviews: views)
            body.axis = .vertical
            body.spacing = 8
            body.isLayoutMarginsRelativeArrangement = true
            body.layoutMargins = UIEdgeInsets(
                top: 12, left: 14, bottom: 12, right: 14)
            body.backgroundColor = UIColor.label.withAlphaComponent(0.06)
            body.layer.cornerRadius = 14
            body.clipsToBounds = true
            let outer = UIStackView(arrangedSubviews: [header, body])
            outer.axis = .vertical
            outer.spacing = 6
            return outer
        }
        let stack = UIStackView(arrangedSubviews: [
            group("外观与手感", [heightRow, heightSlider,
                                titleRow, slider, soundRow,
                                volumeRow]),
            group("性能", [perfButton]),
            hint
        ])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(
                equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        updateValueLabel()
    }

    deinit { PerfLog.livePanelViews -= 1 }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateValueLabel() {
        valueLabel.text = slider.value <= 0.01
            ? "关闭" : "\(Int(slider.value * 100))%"
    }

    @objc private func sliderChanged() {
        updateValueLabel()
        onIntensityChanged?(Double(slider.value))
    }
}

// MARK: - Symbol panel (layout follows the reference screenshot)

/// Symbol key with a replaceable tap handler, so grid
/// buttons can be pooled across category switches
/// instead of allocating up to ~90 UIButtons (plus
/// layers/shadows/UIActions) per reloadGrid and freeing
/// the previous set. One persistent UIAction reads the
/// current handler; reuse never stacks actions.
private final class SymbolButton: UIButton {
    var onTapAction: (() -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        addAction(UIAction { [weak self] _ in
            self?.onTapAction?()
        }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class SymbolPanelView: UIView {
    var onPick: ((String) -> Void)?
    var onBack: (() -> Void)?
    var onNumbers: (() -> Void)?
    var onDelete: (() -> Void)?

    private struct Category {
        let label: String
        let symbols: [String]
    }

    // Static fixed table. This was a computed property:
    // every access (init, each reloadGrid, each category
    // tap) rebuilt all ~600 symbol Strings and category
    // arrays, then freed them -- arena churn per tap.
    // Only the recents category (index 0) is dynamic.
    private static let fixedCategories: [Category] = [
            Category(label: "中", symbols: [
                "_", "—", ";", "#", "%", "&", "^", "*", "+", "=",
                "-", "/", ":", "~", "(", ")", "…", "@", "“", "”",
                "。", "，", "、", "？", "！", "."
            ]),
            Category(label: "英", symbols: [
                ",", ".", "?", "!", "'", "\"", ":", ";", "(", ")",
                "[", "]", "{", "}", "<", ">", "/", "\\", "|", "@",
                "#", "$", "%", "^", "&", "*", "-", "_", "+", "=",
                "~", "`"
            ]),
            Category(label: "《》", symbols: [
                "（）", "【】", "《》", "〈〉", "「」", "『』", "〔〕", "〖〗",
                "［］", "｛｝", "()", "[]", "{}", "<>", "\"\"", "''",
                "“”", "‘’", "(", ")", "[", "]", "{", "}", "<", ">"
            ]),
            Category(label: "$¥€", symbols: [
                "¥", "$", "€", "£", "¢", "₹", "₽", "₩", "₺", "₴",
                "₸", "₱", "฿", "₫", "₦", "₲", "₡", "₵", "₭", "₮",
                "₯", "₰", "₠", "₢", "₣", "₤", "₧", "₨", "₪", "¤"
            ]),
            Category(label: "±÷", symbols: [
                "+", "-", "×", "÷", "±", "∓", "=", "≠", "≈", "<",
                ">", "≤", "≥", "∞", "√", "∛", "∑", "∏", "∫", "∂",
                "∆", "∇", "π", "°", "‰", "%", "‱", "∝", "∈", "∉",
                "⊂", "⊃", "∪", "∩", "∧", "∨", "¬", "∀", "∃", "∅",
                "∴", "∵", "⊥", "∥", "∠", "′", "″", "℃", "℉"
            ]),
            Category(label: "①", symbols: [
                "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩",
                "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳",
                "⓪", "⑴", "⑵", "⑶", "⑷", "⑸", "⑹", "⑺", "⑻", "⑼",
                "Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ", "Ⅵ", "Ⅶ", "Ⅷ", "Ⅸ", "Ⅹ"
            ]),
            Category(label: "ă", symbols: [
                "ā", "á", "ǎ", "à", "ē", "é", "ě", "è", "ī", "í",
                "ǐ", "ì", "ō", "ó", "ǒ", "ò", "ū", "ú", "ǔ", "ù",
                "ǖ", "ǘ", "ǚ", "ǜ", "ü", "ê", "ɑ", "ŋ", "ń", "ň",
                "ǹ", "ḿ", "ế", "ề", "ể", "ễ", "ệ"
            ]),
            Category(label: "あ", symbols: [
                "あ", "い", "う", "え", "お", "か", "き", "く", "け", "こ",
                "さ", "し", "す", "せ", "そ", "た", "ち", "つ", "て", "と",
                "な", "に", "ぬ", "ね", "の", "は", "ひ", "ふ", "へ", "ほ",
                "ま", "み", "む", "め", "も", "や", "ゆ", "よ", "ら", "り",
                "る", "れ", "ろ", "わ", "を", "ん", "ア", "イ", "ウ", "エ",
                "オ", "カ", "キ", "ク", "ケ", "コ", "サ", "シ", "ス", "セ",
                "ソ", "タ", "チ", "ツ", "テ", "ト", "ナ", "ニ", "ヌ", "ネ",
                "ノ", "ハ", "ヒ", "フ", "ヘ", "ホ", "マ", "ミ", "ム", "メ",
                "モ", "ヤ", "ユ", "ヨ", "ラ", "リ", "ル", "レ", "ロ", "ワ",
                "ヲ", "ン"
            ]),
            Category(label: "Ω", symbols: [
                "α", "β", "γ", "δ", "ε", "ζ", "η", "θ", "ι", "κ",
                "λ", "μ", "ν", "ξ", "ο", "π", "ρ", "σ", "τ", "υ",
                "φ", "χ", "ψ", "ω", "Α", "Β", "Γ", "Δ", "Ε", "Ζ",
                "Η", "Θ", "Ι", "Κ", "Λ", "Μ", "Ν", "Ξ", "Ο", "Π",
                "Ρ", "Σ", "Τ", "Υ", "Φ", "Χ", "Ψ", "Ω"
            ]),
            Category(label: "Ä", symbols: [
                "à", "á", "â", "ã", "ä", "å", "æ", "ç", "è", "é",
                "ê", "ë", "ì", "í", "î", "ï", "ñ", "ò", "ó", "ô",
                "õ", "ö", "ø", "œ", "ù", "ú", "û", "ü", "ý", "ÿ",
                "ß", "š", "ž", "À", "Á", "Â", "Ã", "Ä", "Å", "Æ",
                "Ç", "È", "É", "Ê", "Ë", "Ì", "Í", "Î", "Ï", "Ñ",
                "Ò", "Ó", "Ô", "Õ", "Ö", "Ø", "Œ", "Ù", "Ú", "Û",
                "Ü", "Ý", "Ÿ", "Š", "Ž"
            ]),
            Category(label: "ㄅ", symbols: [
                "ㄅ", "ㄆ", "ㄇ", "ㄈ", "ㄉ", "ㄊ", "ㄋ", "ㄌ", "ㄍ", "ㄎ",
                "ㄏ", "ㄐ", "ㄑ", "ㄒ", "ㄓ", "ㄔ", "ㄕ", "ㄖ", "ㄗ", "ㄘ",
                "ㄙ", "ㄚ", "ㄛ", "ㄜ", "ㄝ", "ㄞ", "ㄟ", "ㄠ", "ㄡ", "ㄢ",
                "ㄣ", "ㄤ", "ㄥ", "ㄦ"
            ]),
            Category(label: "★", symbols: [
                "★", "☆", "●", "○", "■", "□", "▲", "△", "◆", "◇",
                "♥", "♡", "♠", "♣", "♦", "♪", "♫", "☀", "☁", "☂",
                "☃", "⚡", "✓", "✔", "✕", "✖", "→", "←", "↑", "↓",
                "↔", "↕", "⇒", "⇔", "※", "§", "¶", "†", "‡", "•",
                "·", "‥", "…", "‾", "¯", "ˉ", "ˇ", "ˋ", "´", "¨"
            ])
    ]

    private var selectedCategory = 1
    private let gridStack = UIStackView()
    private let gridScroll = UIScrollView()
    private var categoryButtons: [UIButton] = []

    private var recentSymbols: [String] {
        get {
            UserDefaults.standard.stringArray(forKey: "recent_symbols")
                ?? ["？", "。", "，", "！", "、", "：", "；", "…", "—", "·"]
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "recent_symbols")
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        PerfLog.livePanelViews += 1

        // Quick strip, as in the screenshot.
        let quickSymbols = ["?", "“", "”", ":", "。", ".", "(", ")"]
        let quickRow = UIStackView()
        quickRow.axis = .horizontal
        quickRow.spacing = 4
        quickRow.distribution = .fillEqually
        for symbol in quickSymbols {
            let button = makeButton(symbol, boxed: false)
            button.onTapAction = { [weak self] in self?.pick(symbol) }
            quickRow.addArrangedSubview(button)
        }
        let close = makeButton("×", boxed: false)
        close.onTapAction = { [weak self] in self?.onBack?() }
        quickRow.addArrangedSubview(close)
        quickRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(quickRow)

        gridStack.axis = .vertical
        gridStack.spacing = 7
        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridScroll.addSubview(gridStack)
        gridScroll.translatesAutoresizingMaskIntoConstraints = false
        gridScroll.showsVerticalScrollIndicator = false
        addSubview(gridScroll)

        // Category bar: back, scrollable categories, delete.
        let back = UIButton(type: .system)
        back.setTitle("←", for: .normal)
        back.titleLabel?.font = .systemFont(ofSize: 20, weight: .semibold)
        back.setTitleColor(.white, for: .normal)
        back.backgroundColor = .systemGreen
        back.layer.cornerRadius = 8
        back.addAction(UIAction { [weak self] _ in self?.onBack?() },
                       for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        addSubview(back)

        let categoryScroll = UIScrollView()
        categoryScroll.showsHorizontalScrollIndicator = false
        categoryScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(categoryScroll)
        let categoryStack = UIStackView()
        categoryStack.axis = .horizontal
        categoryStack.spacing = 4
        categoryStack.translatesAutoresizingMaskIntoConstraints = false
        categoryScroll.addSubview(categoryStack)
        for (index, label) in (["🕘"] + Self.fixedCategories.map(\.label)).enumerated() {
            let button = UIButton(type: .system)
            button.setTitle(label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 17)
            button.setTitleColor(.label, for: .normal)
            button.backgroundColor = UIColor(white: 0, alpha: 0.01)
            button.layer.cornerRadius = 8
            button.tag = index
            button.addTarget(self, action: #selector(categoryTapped(_:)),
                             for: .touchUpInside)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
            categoryButtons.append(button)
            categoryStack.addArrangedSubview(button)
        }

        let delete = UIButton(type: .system)
        delete.setTitle("⌫", for: .normal)
        delete.titleLabel?.font = .systemFont(ofSize: 20)
        delete.setTitleColor(.label, for: .normal)
        delete.backgroundColor = UIColor(white: 0, alpha: 0.01)
        delete.addAction(UIAction { [weak self] _ in self?.onDelete?() },
                         for: .touchUpInside)
        delete.translatesAutoresizingMaskIntoConstraints = false
        addSubview(delete)

        NSLayoutConstraint.activate([
            quickRow.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            quickRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            quickRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            quickRow.heightAnchor.constraint(equalToConstant: 36),

            gridScroll.topAnchor.constraint(equalTo: quickRow.bottomAnchor, constant: 6),
            gridScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            gridScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            gridStack.topAnchor.constraint(equalTo: gridScroll.topAnchor),
            gridStack.bottomAnchor.constraint(equalTo: gridScroll.bottomAnchor),
            gridStack.leadingAnchor.constraint(equalTo: gridScroll.leadingAnchor),
            gridStack.trailingAnchor.constraint(equalTo: gridScroll.trailingAnchor),
            gridStack.widthAnchor.constraint(equalTo: gridScroll.widthAnchor),

            back.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            back.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            back.widthAnchor.constraint(equalToConstant: 52),
            back.heightAnchor.constraint(equalToConstant: 28),
            gridScroll.bottomAnchor.constraint(equalTo: back.topAnchor, constant: -6),

            categoryScroll.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 6),
            categoryScroll.trailingAnchor.constraint(equalTo: delete.leadingAnchor, constant: -6),
            categoryScroll.topAnchor.constraint(equalTo: back.topAnchor),
            categoryScroll.bottomAnchor.constraint(equalTo: back.bottomAnchor),
            categoryStack.topAnchor.constraint(equalTo: categoryScroll.topAnchor),
            categoryStack.bottomAnchor.constraint(equalTo: categoryScroll.bottomAnchor),
            categoryStack.leadingAnchor.constraint(equalTo: categoryScroll.leadingAnchor),
            categoryStack.trailingAnchor.constraint(equalTo: categoryScroll.trailingAnchor),
            categoryStack.heightAnchor.constraint(equalTo: categoryScroll.heightAnchor),

            delete.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            delete.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            delete.widthAnchor.constraint(equalToConstant: 52),
            delete.heightAnchor.constraint(equalToConstant: 28)
        ])
        reloadGrid()
    }

    deinit { PerfLog.livePanelViews -= 1 }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeButton(_ title: String, boxed: Bool = true) -> SymbolButton {
        let button = SymbolButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 20)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.6
        button.setTitleColor(.label, for: .normal)
        if boxed {
            button.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor.systemGray5 : .white
            }
            button.layer.cornerRadius = 6
            button.layer.shadowColor = UIColor.black.cgColor
            button.layer.shadowOffset = CGSize(width: 0, height: 1)
            button.layer.shadowOpacity = 0.15
            button.layer.shadowRadius = 0
        } else {
            // Unboxed (quick row incl. its x close): 1% fill
            // so the whole frame takes touches; transparent
            // frames pass through in the extension (same
            // mechanism as clearAssocButton in VC+TopBar).
            button.backgroundColor = UIColor(white: 0, alpha: 0.01)
        }
        return button
    }

    private func pick(_ symbol: String) {
        var recent = recentSymbols.filter { $0 != symbol }
        recent.insert(symbol, at: 0)
        recentSymbols = Array(recent.prefix(30))
        onPick?(symbol)
        if selectedCategory == 0 { reloadGrid() }
    }

    @objc private func categoryTapped(_ sender: UIButton) {
        selectedCategory = sender.tag
        reloadGrid()
    }

    // Grid pools, retained for the panel's lifetime
    // (the panel itself is released on close, pools with
    // it). Cursors reset per reloadGrid; a pooled view
    // is only ever in one row at a time because the old
    // rows are emptied before any reuse below.
    private var gridButtonPool: [SymbolButton] = []
    private var gridRowPool: [UIStackView] = []
    private var gridSpacerPool: [UIView] = []
    private var gridButtonCursor = 0
    private var gridRowCursor = 0
    private var gridSpacerCursor = 0

    private func nextGridRow() -> UIStackView {
        if gridRowCursor < gridRowPool.count {
            let row = gridRowPool[gridRowCursor]
            gridRowCursor += 1
            return row
        }
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually
        row.heightAnchor.constraint(
            equalToConstant: 48).isActive = true
        gridRowPool.append(row)
        gridRowCursor += 1
        return row
    }

    private func nextGridSpacer() -> UIView {
        if gridSpacerCursor < gridSpacerPool.count {
            let spacer = gridSpacerPool[gridSpacerCursor]
            gridSpacerCursor += 1
            return spacer
        }
        let spacer = UIView()
        gridSpacerPool.append(spacer)
        gridSpacerCursor += 1
        return spacer
    }

    /// Pooled boxed button reconfigured in place. Every
    /// property reloadGrid ever mutates (title, font
    /// size, background, handler) is reset here, so a
    /// button that was the gray 123/delete key cannot
    /// leak that styling into a symbol slot.
    private func nextGridButton(
        _ title: String, special: Bool = false,
        action: @escaping () -> Void) -> SymbolButton {
        let button: SymbolButton
        if gridButtonCursor < gridButtonPool.count {
            button = gridButtonPool[gridButtonCursor]
        } else {
            button = makeButton(title)
            gridButtonPool.append(button)
        }
        gridButtonCursor += 1
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(
            ofSize: special && title == "123" ? 16 : 20)
        button.backgroundColor = special
            ? UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.systemGray4
                    : UIColor(red: 0.67, green: 0.70,
                              blue: 0.74, alpha: 1)
            }
            : UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.systemGray5 : .white
            }
        button.onTapAction = action
        return button
    }

    private func reloadGrid() {
        for (index, button) in categoryButtons.enumerated() {
            button.backgroundColor = index == selectedCategory
                ? UIColor.systemGreen.withAlphaComponent(0.25) : .clear
        }
        // Empty old rows before reuse: pooled buttons /
        // spacers must not still sit in a previous row
        // when nextGrid* hands them out again.
        for arranged in gridStack.arrangedSubviews {
            (arranged as? UIStackView)?.arrangedSubviews
                .forEach { $0.removeFromSuperview() }
            arranged.removeFromSuperview()
        }
        gridButtonCursor = 0
        gridRowCursor = 0
        gridSpacerCursor = 0
        let symbols = selectedCategory == 0
            ? recentSymbols
            : Self.fixedCategories[selectedCategory - 1].symbols
        let columns = 10
        var index = 0
        while index < symbols.count {
            let row = nextGridRow()
            // Chinese category last row matches the screenshot:
            // 123 key, common punctuation, wide delete.
            if selectedCategory == 1, index == 20 {
                row.addArrangedSubview(nextGridButton(
                    "123", special: true) { [weak self] in
                    self?.onNumbers?()
                })
                for symbol in symbols[index...] {
                    row.addArrangedSubview(nextGridButton(
                        symbol) { [weak self] in
                        self?.pick(symbol)
                    })
                }
                row.addArrangedSubview(nextGridButton(
                    "⌫", special: true) { [weak self] in
                    self?.onDelete?()
                })
                gridStack.addArrangedSubview(row)
                break
            }
            for symbol in symbols[index..<min(index + columns, symbols.count)] {
                row.addArrangedSubview(nextGridButton(
                    symbol) { [weak self] in
                    self?.pick(symbol)
                })
            }
            // Pad short rows so key widths stay uniform.
            while row.arrangedSubviews.count < columns {
                row.addArrangedSubview(nextGridSpacer())
            }
            gridStack.addArrangedSubview(row)
            index += columns
        }
        gridScroll.setContentOffset(.zero, animated: false)
    }
}

extension ClipboardPanelView: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { false }

    /// The card pan is for horizontal swipe-to-reveal only.
    /// Without a direction gate it competed with the table's
    /// own vertical scroll pan on every card and won often
    /// enough to make up/down scrolling stutter and stick:
    /// the changed handler ignored vertical movement, but
    /// the gesture had already claimed the touch. Only begin
    /// when the movement is clearly horizontal; vertical
    /// drags belong to the table.
    override func gestureRecognizerShouldBegin(
        _ gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer
        else { return true }
        let v = pan.velocity(in: pan.view)
        return abs(v.x) > abs(v.y)
    }
}
