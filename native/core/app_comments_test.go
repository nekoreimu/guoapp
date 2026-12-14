package core

import (
	"archive/zip"
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Use the distributed module and the real JS runtime, with only HTTP stubbed.
type commentTestHost struct {
	moduleTestHost
	body string
}

func (*commentTestHost) Reserve(context.Context, string, string) (uint64, error) { return 1, nil }
func (*commentTestHost) Retries() int                                            { return 1 }
func (h *commentTestHost) Fetch(_ context.Context, r HTTPRequest) (HTTPResponse, error) {
	h.requests = append(h.requests, r)
	return HTTPResponse{Status: 200, Body: []byte(h.body), URL: r.URL}, nil
}

func TestHongguoComments(t *testing.T) {
	const dir = "../../docs/v1/modules/hongguo"
	raw, err := os.ReadFile(filepath.Join(dir, "latest.json"))
	if err != nil {
		t.Fatal(err)
	}
	var latest managedModuleManifest
	if err := json.Unmarshal(raw, &latest); err != nil {
		t.Fatal(err)
	}
	z, err := zip.OpenReader(filepath.Join(dir, latest.APIs["1"].Path))
	if err != nil {
		t.Fatal(err)
	}
	defer z.Close()
	manifest, err := fs.ReadFile(&z.Reader, moduleManifest)
	if err != nil {
		t.Fatal(err)
	}
	code, err := fs.ReadFile(&z.Reader, moduleEntry)
	if err != nil {
		t.Fatal(err)
	}
	mod, err := parseModule(manifest, code)
	if err != nil {
		t.Fatal(err)
	}
	h := &commentTestHost{moduleTestHost: moduleTestHost{state: map[string][]byte{}}}
	p := mod.provider(h)
	provider, ok := providerAs[CommentProvider](p)
	if !ok {
		t.Fatal("missing comments capability")
	}
	ctx := context.Background()
	chapter := Chapter{ID: "hongguo:11:22", Source: "hongguo", VideoURL: "hongguo-cenc://22"}
	const cursor = `{"session_id":"abc","offset":10}`
	for _, tc := range []struct {
		scope, group, source, replySource, channel, score string
		kind                                              int
	}{
		{"series", "11", "1", "501", "34", "9.5", 2}, {"episode", "22", "4", "504", "18", "", 4},
	} {
		h.body = fmt.Sprintf(`{"code":0,"data":{"common_list_info":{"total":17,"has_more":true,"cursor":%q},"data_list":[
 {"comment":{"comment_id":"a","common":{"status":1,"group_id":%q,"content":{"text":"hello"},"user_info":{"base_info":{"user_name":"name"}}},"expand":{"book_id":"11","score":"9.5"},"stat":{"digg_count":3}}},
 {"comment":{"comment_id":"a","common":{"content":{"text":"duplicate"}}}},
 {"comment":{"comment_id":"b","common":{"group_id":"77","content":{"text":"wrong"}}}},
 {"comment":{"comment_id":"c","common":{"status":0,"content":{"text":"hidden"}}}}
 ]}}`, cursor, tc.group)
		page, err := provider.Comments(ctx, "11", tc.scope, chapter, "")
		if err != nil || page.Total != 17 || page.Cursor != cursor || len(page.Items) != 1 || page.Items[0].Score != tc.score || page.Items[0].Likes != 3 || page.Items[0].Author != "name" {
			t.Fatalf("%s: %+v %v", tc.scope, page, err)
		}
		req := h.requests[len(h.requests)-1]
		var body map[string]any
		if err := json.Unmarshal(req.Body, &body); err != nil {
			t.Fatal(err)
		}
		if req.Method != "POST" || !strings.Contains(req.URL, "/comment/list/"+tc.group+"/v1/") || req.Header["Comment-Source"] != tc.source || req.Header["Server-Channel"] != tc.channel || body["group_id"] != tc.group || body["comment_type"] != float64(tc.kind) || body["business_param"].(map[string]any)["book_id"] != "11" {
			t.Fatalf("bad request: %s %v %v", req.Method, body, req.Header["Comment-Source"])
		}
		if _, ok := body["cursor"]; ok != (tc.scope == "episode") {
			t.Fatal("wrong initial cursor")
		}
		next, err := provider.Comments(ctx, "11", tc.scope, chapter, cursor)
		if err != nil || next.Cursor != "" {
			t.Fatalf("repeated cursor: %+v %v", next, err)
		}
		h.body = fmt.Sprintf(`{"code":0,"data":{"comment":{"comment_id":"a","common":{"group_id":%q},"expand":{"book_id":"11"}},
 "comment_list_info":{"total":12,"has_more":true,"cursor":"10"},"reply_list":[
 {"reply_id":"x","Common":{"content":{"text":"one"},"user_info":{"base_info":{"user_name":"Alice"}}},"stat":{"digg_count":4}},
 {"reply_id":"y","common":{"content":{"text":"two"}},"reply_to_reply_id":"x","reply_to_user_info":{"base_info":{"user_name":"Alice"}}},
 {"reply_id":"x","common":{"content":{"text":"duplicate"}}}
 ]}}`, tc.group)
		replies, err := provider.Replies(ctx, "11", tc.scope, chapter, "a", "")
		if err != nil || replies.Total != 12 || replies.Cursor != "10" || len(replies.Items) != 2 || replies.Items[0].Author != "Alice" || replies.Items[0].Likes != 4 || replies.Items[1].ReplyTo != "Alice" || replies.Items[1].Text != "two" {
			t.Fatalf("%s replies: %+v %v", tc.scope, replies, err)
		}
		req = h.requests[len(h.requests)-1]
		body = nil
		if err := json.Unmarshal(req.Body, &body); err != nil {
			t.Fatal(err)
		}
		params := body["business_param"].(map[string]any)
		_, hasCursor := body["cursor"]
		if req.Method != "POST" || !strings.Contains(req.URL, "/reply/list/a/v1/") || req.Header["Comment-Source"] != tc.replySource || req.Header["Server-Channel"] != tc.channel || body["comment_id"] != "a" || body["group_id"] != tc.group || body["comment_type"] != float64(tc.kind) || params["book_id"] != "11" || params["need_count"] != (tc.scope == "series") || hasCursor != (tc.scope == "episode") {
			t.Fatalf("bad reply request: %v", body)
		}
		next, err = provider.Replies(ctx, "11", tc.scope, chapter, "a", replies.Cursor)
		if err != nil || next.Cursor != "" || !strings.Contains(string(h.requests[len(h.requests)-1].Body), `"cursor":"10"`) {
			t.Fatalf("repeated reply cursor: %+v %v", next, err)
		}
		if _, err := provider.Replies(ctx, "11", tc.scope, chapter, "b", ""); err == nil {
			t.Fatal("accepted replies from a different comment")
		}
		count := len(h.requests)
		if _, err := provider.Replies(ctx, "11", tc.scope, chapter, "a", cursor); err == nil || count != len(h.requests) {
			t.Fatal("accepted a top-level cursor for replies")
		}
	}
	h.body = `{"code":0,"data":{"data_list":[],"extra":{"next_query_danmaku_list_time":1000}}}`
	danmaku, ok := providerAs[DanmakuProvider](p)
	if !ok {
		t.Fatal("missing danmaku provider")
	}
	if _, err := danmaku.Danmaku(ctx, "11", "22", 0, 1000); err != nil {
		t.Fatal(err)
	}
	last := h.requests[len(h.requests)-1]
	if last.Header["Comment-Source"] != "601" || last.Header["Server-Channel"] != "1000" {
		t.Fatal("danmaku headers changed")
	}
	count := len(h.requests)
	if _, err := provider.Comments(ctx, "33", "episode", chapter, ""); err == nil || count != len(h.requests) {
		t.Fatal("accepted a chapter from another series")
	}
}
