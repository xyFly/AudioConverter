import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private nonisolated static let appGroupIdentifier = "group.io.github.xyfly.audioconverter"
    private nonisolated static let sharedImportsDirectoryName = "SharedImports"
    private nonisolated static let urlScheme = "audioconverter"

    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let closeButton = UIButton(type: .system)
    private var didStartHandling = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStartHandling else { return }
        didStartHandling = true
        handleSharedItems()
    }

    private func setupUI() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.25)

        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()

        statusLabel.text = "正在发送到 AudioConverter..."
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        closeButton.setTitle("关闭", for: .normal)
        closeButton.isHidden = true
        closeButton.addTarget(self, action: #selector(dismissExtension), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [spinner, statusLabel, closeButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(stack)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20)
        ])
    }

    private func handleSharedItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            showError("未检测到可导入的视频或音频文件。")
            return
        }

        let providers = items.compactMap(\.attachments).flatMap { $0 }
        let candidateTypes: [UTType] = [.movie, .video, .audio, .data]

        for type in candidateTypes {
            if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) {
                importFile(from: provider, typeIdentifier: type.identifier)
                return
            }
        }

        showError("不支持的文件类型，请选择录屏、视频或音频文件。")
    }

    private func importFile(from provider: NSItemProvider, typeIdentifier: String) {
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] tempURL, error in
            guard let self else { return }

            if let error {
                DispatchQueue.main.async {
                    self.showError("读取共享文件失败：\(error.localizedDescription)")
                }
                return
            }
            guard let tempURL else {
                DispatchQueue.main.async {
                    self.showError("未能获取共享文件路径。")
                }
                return
            }

            do {
                let handoffURL = try Self.copyIntoAppGroup(from: tempURL)
                DispatchQueue.main.async {
                    self.openHostApp(with: handoffURL)
                }
            } catch {
                DispatchQueue.main.async {
                    self.showError("传递文件失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private nonisolated static func copyIntoAppGroup(from sourceURL: URL) throws -> URL {
        let fm = FileManager.default
        guard let containerURL = fm.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw NSError(
                domain: "AudioConverterShareExtension",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "App Group 共享容器不可用，请检查签名配置。"]
            )
        }

        let transferID = UUID().uuidString
        let targetDir = containerURL
            .appendingPathComponent(sharedImportsDirectoryName, isDirectory: true)
            .appendingPathComponent(transferID, isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let rawName = sourceURL.lastPathComponent
        let fileName = rawName.isEmpty ? "shared_media.mov" : rawName
        let destinationURL = targetDir.appendingPathComponent(fileName)
        try fm.copyItem(at: sourceURL, to: destinationURL)

        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "import"
        components.queryItems = [
            URLQueryItem(name: "id", value: transferID),
            URLQueryItem(name: "name", value: fileName)
        ]
        guard let handoffURL = components.url else {
            throw NSError(
                domain: "AudioConverterShareExtension",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法构建主 App 唤醒链接。"]
            )
        }
        return handoffURL
    }

    private func openHostApp(with url: URL) {
        let opened = openURLViaResponderChain(url)
        if opened {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } else {
            showError("未能自动打开 AudioConverter，请手动返回 App 查看。")
        }
    }

    private func openURLViaResponderChain(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func showError(_ message: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        statusLabel.text = message
        closeButton.isHidden = false
    }

    @objc private func dismissExtension() {
        let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        extensionContext?.cancelRequest(withError: cancelError)
    }
}
