import { Action, ActionPanel, Color, Icon, List, Toast, closeMainWindow, open, showHUD, showToast } from "@raycast/api";
import { useCallback, useEffect, useRef, useState } from "react";
import { Entry, Reply, What, ask, bundleId } from "./app";

const icons: Record<string, Icon> = {
  creditcard: Icon.CreditCard,
  finance: Icon.BankNote,
  identity: Icon.Person,
  computer: Icon.Desktop,
  license: Icon.Document,
  travel: Icon.Airplane,
  note: Icon.Paragraph,
  password: Icon.Lock,
};

async function fill(entry: Entry, what: What) {
  // the keyboard has to be back with the app behind Raycast first
  await closeMainWindow({ clearRootSearch: true });
  const reply = await ask({ action: "fill", uuid: entry.uuid, what });
  if (!reply.ok) await showHUD(reply.error ?? "Chưa điền được.");
}

async function copy(entry: Entry, what: What) {
  const reply = await ask({ action: "copy", uuid: entry.uuid, what });
  // the app itself says that it copied
  if (reply.ok) return closeMainWindow({ clearRootSearch: true });
  await showToast({ style: Toast.Style.Failure, title: reply.error ?? "Chưa sao chép được." });
}

export function Entries({ codesOnly = false }: { codesOnly?: boolean }) {
  const [query, setQuery] = useState("");
  const [reply, setReply] = useState<Reply>();
  const [loading, setLoading] = useState(true);
  const latest = useRef(0);
  const askedToUnlock = useRef(false);

  const search = useCallback(
    async (text: string, fresh = false) => {
      const turn = ++latest.current;
      setLoading(true);
      const answer = await ask({ action: "search", query: text, fresh, what: codesOnly ? "totp" : undefined });
      if (turn !== latest.current) return;
      setReply(answer);
      setLoading(false);
      if (answer.code === "locked" && !askedToUnlock.current) {
        askedToUnlock.current = true;
        await ask({ action: "unlock" });
      }
    },
    [codesOnly],
  );

  const first = useRef(true);
  useEffect(() => {
    void search(query, first.current);
    first.current = false;
  }, [query, search]);

  // unlocking and starting happen in the app, which does not tell when it is done
  const waiting = reply?.code === "locked" || reply?.code === "absent";
  useEffect(() => {
    if (!waiting) return;
    const timer = setInterval(() => void search(query, true), 700);
    return () => clearInterval(timer);
  }, [waiting, query, search]);

  const items = reply?.items ?? [];
  const pictures = usePictures(items);
  const here = items.filter((entry) => entry.here);
  const others = items.filter((entry) => !entry.here);
  const row = (entry: Entry) => <Row key={entry.uuid} entry={entry} picture={pictures[entry.uuid]} codeFirst={codesOnly} />;

  return (
    <List
      filtering={false}
      isLoading={loading && !waiting}
      onSearchTextChange={setQuery}
      searchBarPlaceholder={codesOnly ? "Tìm mục có mã OTP…" : "Tìm tên, tài khoản, địa chỉ…"}
    >
      {reply && !reply.ok ? (
        <Problem reply={reply} retry={() => search(query, true)} />
      ) : (
        <>
          <List.EmptyView icon={Icon.MagnifyingGlass} title={loading ? "Đang tìm…" : "Không có mục nào khớp"} />
          <List.Section title="Cho trang hoặc app đang mở">{here.map(row)}</List.Section>
          <List.Section title={here.length > 0 ? "Mục khác" : undefined}>{others.map(row)}</List.Section>
        </>
      )}
    </List>
  );
}

/** The pictures the app shows, kept in memory only. The app reads them on demand, so some take a second question. */
function usePictures(items: Entry[]) {
  const [pictures, setPictures] = useState<Record<string, string>>({});
  const known = useRef(pictures);
  const wanted = items.map((entry) => entry.uuid).join(" ");
  useEffect(() => {
    let stopped = false;
    void (async () => {
      for (let round = 0; round < 12 && !stopped; round++) {
        const missing = wanted.split(" ").filter((uuid) => uuid && !known.current[uuid]);
        if (missing.length === 0) return;
        const { ok, icons } = await ask({ action: "icons", uuids: missing });
        if (!ok) return;
        const found = Object.entries(icons ?? {}).map(([uuid, png]) => [uuid, `data:image/png;base64,${png}`]);
        if (found.length > 0) {
          known.current = { ...known.current, ...Object.fromEntries(found) };
          if (!stopped) setPictures(known.current);
        }
        await new Promise((resolve) => setTimeout(resolve, 150));
      }
    })();
    return () => {
      stopped = true;
    };
  }, [wanted]);
  return pictures;
}

function Row({ entry, picture, codeFirst }: { entry: Entry; picture?: string; codeFirst: boolean }) {
  const accessories: List.Item.Accessory[] = [];
  if (entry.favorite) accessories.push({ icon: { source: Icon.Star, tintColor: Color.Yellow }, tooltip: "Yêu thích" });
  if (entry.code) accessories.push({ tag: "OTP", tooltip: "Có mã OTP" });
  if (entry.host) accessories.push({ text: entry.host });

  // the app looks which fields the page has, so this also works on a sign-in in two steps
  const signIn = entry.password && entry.login && (
    <Action key="signin" title="Đăng Nhập" icon={Icon.Key} onAction={() => fill(entry, "signin")} />
  );
  const password = entry.password && <Action key="password" title="Điền Mật Khẩu" icon={Icon.Key} onAction={() => fill(entry, "password")} />;
  const both = entry.password && entry.login && (
    <Action key="both" title="Điền Tài Khoản Và Mật Khẩu" icon={Icon.PersonLines} onAction={() => fill(entry, "both")} />
  );
  const code = entry.code && (
    <Action
      key="code"
      title="Điền Mã OTP"
      icon={Icon.Clock}
      shortcut={{ modifiers: ["cmd"], key: "t" }}
      onAction={() => fill(entry, "totp")}
    />
  );
  const login = entry.login && (
    <Action
      key="login"
      title="Điền Tài Khoản"
      icon={Icon.Person}
      shortcut={{ modifiers: ["cmd"], key: "u" }}
      onAction={() => fill(entry, "login")}
    />
  );

  return (
    <List.Item
      title={entry.title}
      subtitle={entry.login}
      icon={picture ? { source: picture } : (icons[entry.category] ?? Icon.Key)}
      accessories={accessories}
      actions={
        <ActionPanel>
          <ActionPanel.Section title="Điền">
            {codeFirst ? [code, signIn, both, password, login] : [signIn, both, password, code, login]}
          </ActionPanel.Section>
          <ActionPanel.Section title="Sao chép">
            {entry.password && (
              <Action
                title="Sao Chép Mật Khẩu"
                icon={Icon.CopyClipboard}
                shortcut={{ modifiers: ["cmd", "shift"], key: "c" }}
                onAction={() => copy(entry, "password")}
              />
            )}
            {entry.code && (
              <Action
                title="Sao Chép Mã OTP"
                icon={Icon.CopyClipboard}
                shortcut={{ modifiers: ["cmd", "shift"], key: "t" }}
                onAction={() => copy(entry, "totp")}
              />
            )}
            {entry.login && (
              <Action
                title="Sao Chép Tài Khoản"
                icon={Icon.CopyClipboard}
                shortcut={{ modifiers: ["cmd", "shift"], key: "u" }}
                onAction={() => copy(entry, "login")}
              />
            )}
          </ActionPanel.Section>
        </ActionPanel>
      }
    />
  );
}

function Problem({ reply, retry }: { reply: Reply; retry: () => void }) {
  const views = {
    absent: { icon: Icon.Power, title: "Enpass Companion chưa chạy", text: "Bấm ↵ để mở app. App đang mở mà vẫn thấy dòng này thì cần cập nhật app.", action: "Mở Enpass Companion", run: () => open(`file:///Applications/EnpassCompanion.app`, bundleId) },
    locked: { icon: Icon.Lock, title: "Vault đang khóa", text: "Mở khóa trong Enpass Companion, danh sách sẽ tự hiện.", action: "Mở Khóa", run: () => ask({ action: "unlock" }) },
    unapproved: {
      icon: Icon.Key,
      title: "Cho phép Raycast dùng vault?",
      text: "Bấm ↵, rồi chọn Cho phép trong hộp hỏi của Enpass Companion.",
      action: "Hỏi Quyền",
      run: async () => {
        await ask({ action: "connect" });
        retry();
      },
    },
  };
  const view = views[reply.code as keyof typeof views] ?? {
    icon: Icon.Warning,
    title: reply.error ?? "Có lỗi",
    text: reply.code === "refused" ? "Cần Raycast bản 2 trở lên, tải từ raycast.com." : "",
    action: "Thử Lại",
    run: retry,
  };
  return (
    <List.EmptyView
      icon={view.icon}
      title={view.title}
      description={view.text}
      actions={
        <ActionPanel>
          <Action title={view.action} onAction={() => void view.run()} />
        </ActionPanel>
      }
    />
  );
}
