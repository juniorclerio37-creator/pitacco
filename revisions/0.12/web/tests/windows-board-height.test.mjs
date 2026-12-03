import test from 'node:test';
import assert from 'node:assert/strict';
import {windowsBoardHeight} from '../windowsBoardHeight.mjs';
test('Windows board adapts to window height and the actual top of the board',()=>{
 assert.equal(windowsBoardHeight(720,130),570);
 assert.equal(windowsBoardHeight(1080,180),880);
 assert.equal(windowsBoardHeight(900,220),660);
 assert.equal(windowsBoardHeight(400,260),240);
 assert.equal(windowsBoardHeight(720,-20),700);
 assert.equal(windowsBoardHeight(NaN,10),480);
});
