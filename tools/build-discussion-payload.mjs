import { readFileSync, writeFileSync, statSync } from 'node:fs';

const BODY_PATH = 'D:/dsh/output/goal-bug/discussion-7198-comment.md';
const OUT_PATH = 'D:/dsh/logs/discussion-7198-payload.json';
const DISCUSSION_ID = 'D_kwDOT3T1g84ApYih';

const body = readFileSync(BODY_PATH, 'utf8');
const payload = {
  query: 'mutation($id: ID!, $body: String!) { addDiscussionComment(input: {discussionId: $id, body: $body}) { comment { id url createdAt } } }',
  variables: { id: DISCUSSION_ID, body },
};
writeFileSync(OUT_PATH, JSON.stringify(payload), 'utf8');
console.log('payload bytes=', statSync(OUT_PATH).size);
