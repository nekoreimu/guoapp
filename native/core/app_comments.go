package core

import (
	"context"
	"errors"
)

type CommentItem struct {
	ID        string `json:"id"`
	Author    string `json:"author"`
	ReplyTo   string `json:"replyTo,omitempty"`
	Text      string `json:"text"`
	Score     string `json:"score"`
	Likes     int64  `json:"likes"`
	Replies   int64  `json:"replies"`
	Timestamp int64  `json:"timestamp"`
}

type CommentPage struct {
	Items  []CommentItem `json:"items"`
	Total  int64         `json:"total"`
	Cursor string        `json:"cursor"`
}

type CommentProvider interface {
	Comments(ctx context.Context, seriesID, scope string, chapter Chapter, cursor string) (CommentPage, error)
	Replies(ctx context.Context, seriesID, scope string, chapter Chapter, commentID, cursor string) (CommentPage, error)
}

func (p *jsProvider) Comments(ctx context.Context, seriesID, scope string, chapter Chapter, cursor string) (CommentPage, error) {
	var page CommentPage
	err := p.call(ctx, "comments", &page, seriesID, scope, chapter, cursor)
	return page, err
}

func (p *jsProvider) Replies(ctx context.Context, seriesID, scope string, chapter Chapter, commentID, cursor string) (CommentPage, error) {
	var page CommentPage
	err := p.call(ctx, "replies", &page, seriesID, scope, chapter, commentID, cursor)
	return page, err
}

func (engine *nativeEngine) nativeComments(ctx context.Context, input nativeInput) (any, error) {
	source, seriesID, valid := SplitProviderDramaID(input.Drama.ID)
	if !valid || len(input.Cursor) > 8192 || len(input.CommentID) > 120 {
		return nil, errors.New("评论请求参数无效")
	}
	switch input.Command {
	case "series":
		input.Chapter = Chapter{}
	case "episode":
		if input.Chapter.ID == "" || input.Chapter.MediaType == "audio" {
			return nil, errors.New("单集信息无效")
		}
	default:
		return nil, errors.New("评论类型无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	provider, ok := providerAs[CommentProvider](p)
	if !ok {
		return nil, errors.New("当前片源没有提供评论数据")
	}
	if input.CommentID != "" {
		return provider.Replies(ctx, seriesID, input.Command, input.Chapter, input.CommentID, input.Cursor)
	}
	return provider.Comments(ctx, seriesID, input.Command, input.Chapter, input.Cursor)
}
