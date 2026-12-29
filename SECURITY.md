# Security and privacy

IVGobo executes local scene code. Use trusted scenes and agents, and choose a dedicated working folder. A connected agent may read sources and inspect inputs there. Project files contain conversation history. The built-in assistant can send attached content, requested tool results and frame images to the configured API.

To report a suspected vulnerability, use **Report a vulnerability** in the repository's **Security** tab when available. If the private channel is unavailable, request a private contact from the maintainer without posting technical details.

Include the affected version, the Mac and macOS version, what you observed and how to reproduce it using synthetic data. Keep credentials, private projects, personal paths, signing assets and private reports out of public issues and pull requests.

## Local files and the assistant

The built-in assistant uses a separate MCP process for the current project. Its child environment excludes OPENAI_API_KEY. The saved credential belongs in macOS Keychain. Changing the active key stops the chat turn and clears project mode. Draft and Project tools have different permissions. Project tools can read and change files in the working folder, execute scenes and send requested results, including images, to OpenAI. A stopped turn may already have sent data or started a render. Check saved activity before retrying. Conversation history, action receipts and reported token totals can travel with the project file.

Movie inspection reads a local file by name through AVFoundation or the built-in IVGobo DXV3 reader. It rejects paths outside the folder, symbolic links and files with multiple hard links. The decoder disallows external media references. Checks before and after decoding detect ordinary changes in file identity, length or modification time. They do not provide a filesystem sandbox or protect against a hostile local writer. Keep the working folder under your control.

New project files, recovery documents and migration backups request owner-only access (0600). Existing documents retain their file permissions on normal atomic saves on APFS. A save must first open the document for writing. Permissions on shared volumes can depend on the filesystem, ACLs and mount options. Existing shared projects are not made private automatically. Job directories and batch journals may contain working filenames and source text. Protect the whole folder when sharing it.

The local monitor validates message sizes, event fields and project identifiers. A channel name and a project ID are not authentication of another process in the same login session. Use a trusted account. The player, movie inspector and scene media reader restrict external AVFoundation media references.
